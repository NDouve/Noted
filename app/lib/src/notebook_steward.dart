// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

part of 'notebook.dart';

// The steward in Binder settings (curator stage 1; design 2026-12-08-02 task
// 4, revision 3): the binder file's steward settings, written only through
// the binder store's change path; migration from a steward box; the effective
// steward from saved files; Revoke with its pending set and the mirror into
// the migrated box; the retire before a delete or move; the inbox actions.

/// What Binder settings shows of a binder's steward.
final class StewardView {
  const StewardView({
    required this.binderPath,
    required this.binderId,
    required this.effective,
    this.settings,
    this.inbox,
    this.inboxes = const [],
    this.skipped,
    this.guardedPages = 0,
  });

  final String binderPath;
  final String binderId;
  final EffectiveSteward effective;

  /// The settings as the binder file stores them, or null.
  final StewardSettings? settings;

  /// The binder's one inbox: its page, box and saved data. Null: none, or two.
  final ({String page, String box, StewardInboxData data})? inbox;

  /// Every inbox box of the binder, as (page, box).
  final List<(String, String)> inboxes;

  /// Why migration was skipped (Connect is refused then), or null.
  final String? skipped;

  /// Pages tightened to Guarded (the steward can't see them).
  final int guardedPages;

  StewardInBinder? get inBinder =>
      effective is StewardInBinder ? effective as StewardInBinder : null;
}

// The zone key of the [_StewardGrant] a reading runs under.
final Object _stewardGrantKey = Object();

// The folders [look] answered for count as answered for a reading of binder [path]'s
// steward, until it is [over].
class _StewardGrant {
  _StewardGrant(this.look, this.path);
  final DriveLook look;
  final String path;
  bool over = false;

  bool covers(String folder) => !over && look.covers(folder);
}

/// What Binder settings says when the steward box can't be checked before a
/// delete or move (B4).
const String stewardRetireRefusedText =
    "The steward box can't be checked right now.";

/// What a delete or move of the steward box says when a recorded version of it
/// is refused: trying again changes nothing until that version is repaired.
const String stewardRemoveRefusedText =
    "The steward box holds a version that can't be read, so it can't be removed or moved. "
    'If you deleted it on the page, undo that so the page can be saved.';

/// The text a migrated steward box shows on its page.
const String stewardMovedBoxText = 'Moved to Binder settings';

/// The text any other steward box of a binder with settings shows (rule 5).
const String stewardForeignBoxText =
    "Not used: this binder's steward is in Binder settings";

final RegExp _stewardIdInName = RegExp(r'^([0-9a-f]{16})');

// A page's own file, not a copy of it.
final RegExp _stewardOwnPageFile = RegExp(r'^[0-9a-f]{16}\.canvas$');

/// A note, flow or AI box a steward made (its owner is a steward) that no
/// steward of the binder resolves to now (task 4b): reassign recovers it.
final class StewardOrphan {
  const StewardOrphan({
    required this.page,
    required this.pageTitle,
    required this.box,
    required this.typeId,
    required this.name,
    this.skip,
  });

  final String page;
  final String pageTitle;
  final String box;
  final String typeId;

  /// The first line of the box.
  final String name;

  /// Why reassign skips it now, or null.
  final String? skip;
}

/// A box (or a whole page, [box] empty) reassign did not assign, and why.
final class StewardSkip {
  const StewardSkip(this.page, this.box, this.reason);

  final String page;
  final String box;
  final String reason;
}

/// What reassign did.
typedef StewardReassignResult = ({int assigned, List<StewardSkip> skipped});

/// Why reassign skips a box a Writer code is being issued for (0249).
const String stewardReassignBusyText =
    'busy: a Writer code is being issued';

/// Reassign's refusal text while the steward has no live code.
const String stewardReassignNeedsCodeText = 'Connect the steward first.';

/// A steward inbox as saved: its record, the record's exact text and its
/// decoded data.
typedef StewardInboxRead = ({BoxRecord record, String raw, StewardInboxData data});

extension NotebookSteward on Notebook {
  // Reading -------------------------------------------------------------------

  BinderSection? _stewardSection(String binderPath) => _binders[binderPath];

  /// Test seam: [view] is what [binderPath]'s steward reading holds now.
  @visibleForTesting
  void putStewardViewForTest(String binderPath, StewardView view) =>
      _stewardViews[binderPath] = view;

  // The sections listed with binder id [binderId], the first one first.
  List<BinderSection> _stewardSectionsOf(String binderId) => [
    for (final s in _binders.values)
      // Or one whose binder file isn't usable now, by the id last recorded
      // (none recorded: its bytes decide in [_stewardInputs]).
      if ((s.saved ?? s.binder)?.id == binderId ||
          ((s.saved ?? s.binder) == null &&
              (_binderIds[Notebook._key(s.path)] ?? binderId) == binderId))
        s,
  ];

  // The `*.canvas` names in [listed] that are absent while a replace's aside
  // (`.cas-old`, `.cas-verified`) is there. A replace moves the page aside
  // before it is absent; a lone `.tmp` is a crashed save's, never swept, and
  // says nothing about the page.
  static Set<String> _stewardPagesBeingReplaced(List<FileSystemEntity> listed) {
    final names = {
      for (final e in listed) e.path.split(RegExp(r'[\\/]')).last,
    };
    final leftover = RegExp(r'^(.+\.canvas)\..+\.(cas-old|cas-verified)$');
    return {
      for (final n in names)
        if (leftover.firstMatch(n)?.group(1) case final page?)
          if (!names.contains(page)) page,
    };
  }

  /// Test seam: awaited after a folder's page files are listed for the
  /// steward and before they are read.
  static Future<void> Function(String folder)? filesListedHookForTest;

  /// Test seam: runs once a copy delete has waited for the readings under way
  /// and is about to unlink.
  @visibleForTesting
  static Future<void> Function()? copyDeleteStartedHookForTest;

  /// Test seam: runs when a steward reading starts waiting for a copy delete.
  @visibleForTesting
  static void Function()? copyDeleteGateWaitedHookForTest;

  /// Test seam for the page-read gate: called with 'waiting' when a steward's
  /// read of a page file waits for a save, 'reading' when it starts (counted;
  /// awaited, so a test can hold it), 'save waiting' when a save waits for a
  /// reading and 'write waiting' when a page write or delete does.
  @visibleForTesting
  static Future<void>? Function(String phase)? stewardPageReadHookForTest;

  // Every `*.canvas` file of [s]'s folder as saved now (rule 3).
  //
  // [shown]: what the listings of this call showed, by path key, with the pages
  // registered at each then. A file may be left out of the result, as a copy
  // merged and removed, only if it is neither `<id>.canvas` nor a file a page
  // is registered at; every other one is read or reported unreadable.
  Future<List<StewardPageFile>> _stewardFilesOf(
    BinderSection s,
    Binder binder, {
    int listing = 1,
    Map<String, ({String path, Set<String> registered})>? shown,
  }) async {
    final seen = shown ?? {};
    // One identity and one spelling per file: a drive root already ends in a
    // separator, and a page made there is registered with a second one.
    final folder = s.path.endsWith('/') || s.path.endsWith(Platform.pathSeparator) ? s.path : '${s.path}${Platform.pathSeparator}';
    String keyOf(String path) => Notebook._key(path).replaceFirst(RegExp(r'(?<=[^/])//+(?=[^/]*$)'), '/');
    Set<String> registeredAt(String key) {
      final cut = key.lastIndexOf('/');
      return {?_pathId[key], ?_pathId['${key.substring(0, cut)}/${key.substring(cut)}']};
    }

    void note(String name) {
      final path = '$folder$name';
      final entry = seen[keyOf(path)] ??= (path: path, registered: <String>{});
      entry.registered.addAll(registeredAt(keyOf(path)));
    }

    bool mayDrop(String path) {
      final key = keyOf(path);
      return !_stewardOwnPageFile.hasMatch(path.split(RegExp(r'[\\/]')).last) &&
          registeredAt(key).isEmpty &&
          (seen[key]?.registered.isEmpty ?? true);
    }

    // The ids a page file that can't be read may hold: its name's, and those
    // registered at it. A name without an id stays "any page".
    Set<String> mayBe(String path) {
      final named = _stewardIdInName.firstMatch(path.split(RegExp(r'[\\/]')).last)?.group(1);
      final key = keyOf(path);
      return named == null ? const {} : {named, ...?seen[key]?.registered, ...registeredAt(key)};
    }

    final out = <StewardPageFile>[];
    final dir = Directory(s.path);
    var listed = <FileSystemEntity>[];
    // A page being replaced is briefly absent (set aside, its new bytes still
    // a temporary file): listed again shortly, and if still so it counts as
    // unreadable, never as a page that lost the migrated box (rule 4).
    var replacing = <String>{};
    for (var tries = 0; ; tries++) {
      try {
        listed = await dir.list(followLinks: false).toList();
      } on FileSystemException {
        return [StewardPageFile.unreadable(s.path)];
      }
      replacing = _stewardPagesBeingReplaced(listed);
      for (final e in listed) {
        if (e is! File) continue;
        final name = e.path.split(RegExp(r'[\\/]')).last;
        final real = stubTargetName(name) ?? name;
        if (real.endsWith('.canvas')) note(real);
      }
      replacing.forEach(note);
      if (replacing.isEmpty || tries == 4) break;
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    await filesListedHookForTest?.call(s.path);
    for (final name in replacing) {
      final m = _stewardIdInName.firstMatch(name);
      out.add(
        StewardPageFile.unreadable(
          '$folder$name',
          mayBe: {?m?.group(1)},
        ),
      );
    }
    for (final e in listed) {
      if (e is! File) continue;
      final name = e.path.split(RegExp(r'[\\/]')).last;
      final stub = stubTargetName(name);
      if (stub != null) {
        if (!stub.endsWith('.canvas')) continue;
        final m = _stewardIdInName.firstMatch(stub);
        out.add(
          StewardPageFile.unreadable(
            '$folder$stub',
            mayBe: {?m?.group(1)},
          ),
        );
        continue;
      }
      if (!name.endsWith('.canvas')) continue;
      final m = _stewardIdInName.firstMatch(name);
      switch (await _stewardPageRead(() => _read(e.path))) {
        // A copy listed, then gone (merged and removed meanwhile): the folder
        // is listed again, a few times. Never for a page's own or registered
        // file: it may be absent for a moment in a replace.
        case StoredMissing() when listing < 4 && mayDrop(e.path):
          return _stewardFilesOf(s, binder, listing: listing + 1, shown: seen);
        case final StoredBytes r:
          try {
            final page = readPage(r.pageText);
            final chain = [page.meta, ..._metaChain(page.id).skip(1)];
            out.add(
              StewardPageFile.read(
                e.path,
                page,
                stewardTypeAllowed: effectiveBoxTypeAllowed(
                  stewardBoxTypeId,
                  chain,
                  binder: binder,
                ).allowed,
              ),
            );
          } on Object {
            out.add(StewardPageFile.unreadable(e.path, mayBe: {?m?.group(1)}));
          }
        default:
          // A page's own or registered file that is gone, a copy gone after the
          // last listing, or a file that can't be read: it may hold the box.
          out.add(StewardPageFile.unreadable(e.path, mayBe: mayBe(e.path)));
      }
    }
    // Shown by an earlier listing and not by the last one.
    final held = {for (final f in out) keyOf(f.path)};
    for (final MapEntry(:key, value: (:path, registered: _)) in seen.entries) {
      if (held.contains(key) || mayDrop(path)) continue;
      out.add(StewardPageFile.unreadable(path, mayBe: mayBe(path)));
    }
    return out;
  }

  // Whether [folder] answers a steward reading of binder [path] (0316). If not, the
  // binder's steward is read again once it does, with every folder that reading asks
  // about: one look for the binder, so that all their answers serve one reading.
  Future<bool> _stewardMayRead(String folder, String path) async {
    final granted = Zone.current[_stewardGrantKey];
    if (granted is _StewardGrant && granted.path == path && granted.covers(folder)) return true;
    if (await _inFlight('steward reading question', () => _folderAnswers(folder))) return true;
    if (_disposed) return false;
    _spawnOutside(
      () => unawaited(
        _look('steward:${Notebook._key(path)}', () => _stewardFoldersOf(path), (look) async {
          if (!_gate.turn(look, more: true)) return false;
          if (_binders.containsKey(path)) await _track('steward reading of $path', _stewardReadFor(look, path));
          return true;
        }),
      ),
    );
    return false;
  }

  // The folders a steward reading of binder [path] asks about; none once it left
  // the list.
  List<String> _stewardFoldersOf(String path) {
    final s = _binders[path];
    if (s == null) return const [];
    final id = (s.saved ?? s.binder)?.id ?? _binderIds[Notebook._key(path)];
    return [
      path,
      if (id != null)
        for (final other in _stewardSectionsOf(id))
          if (other.path != path) other.path,
    ];
  }

  // The reading of binder [path]'s steward for [look], with what it finds owed and
  // the migration of a box that waits for it. The folders [look] answered for aren't
  // asked again until all that ends, or a drive that is always slow would never get
  // there. It stands for that question only: every check before a write is made.
  Future<void> _stewardReadFor(DriveLook look, String path) {
    final grant = _StewardGrant(look, path);
    return runZoned(() async {
      try {
        NotebookSteward.refreshedForTest?.add(path);
        final open = currentId;
        if (open != null && _loc[open] == path && _stewardBoxWaits(open)) {
          try {
            await migrateSteward(path);
          } on Object catch (e) {
            debugPrint('Migrating the steward of $path failed: $e'); // it can be shown all the same
          }
        }
        final view = await stewardView(path, settle: false);
        if (view != null) await _stewardSettle(path, view);
      } on Object catch (e) {
        debugPrint('Reading the steward of $path failed: $e');
      } finally {
        grant.over = true;
      }
    }, zoneValues: {_stewardGrantKey: grant});
  }

  // The binder file as saved now, the copies rule 2 counts and every page file
  // of every folder with its id.
  Future<
    ({Binder binder, List<StewardCopy> copies, List<StewardPageFile> files})?
  >
  _stewardInputs(BinderSection s) async {
    // A copy delete in progress goes first (the gate is two-way): a reading
    // would hold the copy's aside open.
    // The last check and the count have no await between them.
    final end = DateTime.now().add(const Duration(seconds: 10));
    var told = false;
    while (_copyDeletes > 0 && DateTime.now().isBefore(end)) {
      if (!told) {
        told = true;
        copyDeleteGateWaitedHookForTest?.call();
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    _stewardReads++;
    try {
      return await _stewardInputsRead(s);
    } finally {
      _stewardReads--;
    }
  }

  /// Runs [read], a read of a page file for the steward, so that it never holds
  /// the file open while a save of this notebook replaces it (errno 32 on
  /// Windows failed the save). It waits for the save chain to be idle, unless
  /// it runs inside a chain job (then nothing else saves), and counts as a
  /// reading while it runs; a save waits for the readings ([_pageReadersIdle]).
  /// Bounded: a chain that stays busy doesn't block the reading for ever.
  Future<T> _stewardPageRead<T>(Future<T> Function() read) async {
    final started = DateTime.now();
    final last = _readLastAt;
    // A walk starts its own budget after a quiet 2 s. While a reading waits,
    // one that comes shares its end, or each would make the others wait longer.
    if (_readBudgetEnd == null || (_readsWaiting == 0 && (last == null || started.difference(last) > const Duration(seconds: 2)))) {
      _readBudgetEnd = started.add(const Duration(seconds: 10));
    }
    final end = _readBudgetEnd!;
    var told = false;
    _readsWaiting++;
    try {
      // Woken by the chain going idle or the replace ending, not polled. The last
      // check is synchronous with the count below.
      while (DateTime.now().isBefore(end) && _pageGateBlocks()) {
        if (!told) {
          told = true;
          await NotebookSteward.stewardPageReadHookForTest?.call('waiting');
        }
        // Tracked: a notebook that settles waits for a reading held back here.
        await _inFlight('steward page read wait', () {
          if (!_chain.insideJob && !_chain.isIdle) return _waitOrDeadline(_chain.idle, end);
          final ticketEnd = _liveTicketEnd();
          if (ticketEnd == null) return Future<void>.value();
          return _waitOrDeadline((_pageWritesSignal ??= Completer<void>()).future, ticketEnd.isBefore(end) ? ticketEnd : end);
        });
      }
    } finally {
      _readsWaiting--;
    }
    _readLastAt = DateTime.now();
    // No await between the last check of the chain and the count.
    if (_stewardPageReaders++ == 0) {
      _pageReadersEpisodeEnd = DateTime.now().add(const Duration(seconds: 10));
    }
    try {
      await NotebookSteward.stewardPageReadHookForTest?.call('reading');
      return await read();
    } finally {
      // A read slower than the quiet gap doesn't renew the wait budget.
      _readLastAt = DateTime.now();
      if (--_stewardPageReaders == 0) {
        _pageReadersSignal?.complete();
        _pageReadersSignal = null;
      }
    }
  }

  /// A page write or delete outside the save chain: it waits for the readings
  /// under way before it takes the folder lock ([beforeLock]), re-checks under
  /// the lock right before the store call ([enter], which counts it as a page
  /// write), and ends with [done]. From the start until [enter] it holds new
  /// readings back, so a walk that re-enters between pages can't starve it.
  ({Future<void> Function() beforeLock, Future<void> Function() enter, void Function() done}) _pageWriteTicket() {
    final key = Object();
    void done() {
      if (_pageTickets.remove(key) != null) {
        // Readers re-check: a hung, expired ticket must not delay a wake-up.
        _pageWritesSignal?.complete();
        _pageWritesSignal = null;
      }
    }

    return (
      beforeLock: () async {
        _pageTickets[key] = DateTime.now();
        try {
          if (_stewardPageReaders > 0) {
            await NotebookSteward.stewardPageReadHookForTest?.call('write waiting');
            await _pageReadersIdle();
          }
        } on Object {
          done();
          rethrow;
        }
      },
      enter: () async {
        if (_stewardPageReaders > 0) await _pageReadersIdle();
      },
      done: done,
    );
  }

  /// Whether a steward reading has to wait now: the chain is busy (and the
  /// reading isn't in one of its jobs) or a page write is live.
  bool _pageGateBlocks() => (!_chain.insideJob && !_chain.isIdle) || _liveTicketEnd() != null;

  /// When the latest live page write ticket stops holding readings back (10 s
  /// after it started), or null when none is live.
  DateTime? _liveTicketEnd() {
    final now = DateTime.now();
    DateTime? latest;
    for (final t in _pageTickets.values) {
      final end = t.add(const Duration(seconds: 10));
      if (end.isAfter(now) && (latest == null || end.isAfter(latest))) latest = end;
    }
    return latest;
  }

  /// A save job's wait for the steward's page readings under way (see
  /// [_stewardPageRead]); bounded.
  Future<void> _pageReadersIdle() async {
    final end = _pageReadersEpisodeEnd ?? DateTime.now().add(const Duration(seconds: 10));
    var told = false;
    while (_stewardPageReaders > 0 && DateTime.now().isBefore(end)) {
      if (!told) {
        told = true;
        await NotebookSteward.stewardPageReadHookForTest?.call('save waiting');
      }
      final signal = _pageReadersSignal ??= Completer<void>();
      await _waitOrDeadline(signal.future, end);
    }
  }

  /// Completes when [signal] does or at [end]. The timer is cancelled when the
  /// wait ends: a pending timer would break a widget test's fake clock.
  Future<void> _waitOrDeadline(Future<void> signal, DateTime end) {
    final done = Completer<void>();
    final left = end.difference(DateTime.now());
    final timer = Timer(left.isNegative ? Duration.zero : left, () {
      if (!done.isCompleted) done.complete();
    });
    unawaited(signal.then((_) {
      if (!done.isCompleted) done.complete();
    }));
    return done.future.whenComplete(timer.cancel);
  }

  /// Waits until no reading of a steward's files is under way. A reading lists
  /// the binder folder's leftovers, so a delete of a copy there waits for it
  /// first: the reader would hold the copy's aside open and the delete fail
  /// (errno 32 on Windows). Bounded: a reading that hangs doesn't block it.
  Future<void> _stewardReadingsIdle() async {
    final end = DateTime.now().add(const Duration(seconds: 10));
    while (_stewardReads > 0 && DateTime.now().isBefore(end)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  Future<
    ({Binder binder, List<StewardCopy> copies, List<StewardPageFile> files})?
  >
  _stewardInputsRead(BinderSection s) async {
    if (!await _stewardMayRead(s.path, s.path)) return null;
    final read = await _stewardPageRead(() => _binderStore(Directory(s.path)).read());
    if (read is! BinderFound) return null;
    final binder = read.binder;
    final copies = <StewardCopy>[];
    final files = <StewardPageFile>[];
    for (final other in _stewardSectionsOf(binder.id)) {
      if (!await _stewardMayRead(other.path, s.path)) {
        if (identical(other, s)) return null;
        copies.add(StewardCopy.unusable(other.path)); // it blocks, as one that can't be read
        continue;
      }
      if (!identical(other, s)) {
        // Its binder file as saved, not as remembered: one that can't be
        // used blocks (rule 2).
        final path = '${other.path}${Platform.pathSeparator}$binderFileName';
        BinderRead? r;
        try {
          r = await _stewardPageRead(() => _binderStore(Directory(other.path)).read());
        } on Object {
          r = null;
        }
        if (r is BinderFound) {
          if (r.binder.id != binder.id) continue; // another binder now
          copies.add(StewardCopy.readable(path, r.binder));
        } else {
          // Not usable: what its bytes show; another binder's id doesn't
          // count, anything else blocks.
          final got = await _stewardPageRead(() => _read(path));
          // No binder file there and no id recorded: nothing to count.
          if (got is StoredMissing &&
              _binderIds[Notebook._key(other.path)] == null) {
            continue;
          }
          final copy = stewardCopyOf(path, got is StoredBytes ? got.bytes : null);
          final id = copy.binder?.id ?? copy.binderId;
          if (id != null && id != binder.id) continue;
          copies.add(StewardCopy.unusable(path, binderId: id));
          continue;
        }
      }
      final BinderSweep sw;
      try {
        sw = await _stewardPageRead(() => _binderStore(Directory(other.path)).sweepLeftovers(restore: false));
      } on Object {
        copies.add(StewardCopy.unusable(other.path));
        continue;
      }
      for (final c in sw.copies) {
        if (!isStewardCopyName(c.name)) continue;
        copies.add(
          c.bytes == null
              ? StewardCopy.unusable(c.path)
              : stewardCopyOf(c.path, c.bytes),
        );
      }
      files.addAll(await _stewardFilesOf(other, binder));
    }
    return (binder: binder, copies: copies, files: files);
  }

  /// The binder's steward as its saved files give it now, for Binder settings
  /// and the badge; null when the binder file can't be read. Also lands what
  /// the evaluation finds owed (rule 2's merge of counting copies, rule 4's
  /// clearing of `retired`, pending mirrors), each as its own change.
  Future<StewardView?> stewardView(
    String binderPath, {
    bool settle = true,
  }) async {
    if (_disposed) return null;
    final s = _stewardSection(binderPath);
    if (s == null || !s.available) return null;
    final inputs = await _stewardInputs(s);
    if (inputs == null) return null;
    final effective = effectiveSteward(
      binder: inputs.binder,
      copies: inputs.copies,
      files: inputs.files,
    );
    final inboxes = <(String, String, NotedPage)>[];
    final seen = <String>{};
    for (final f in inputs.files) {
      final p = f.page;
      if (p == null) continue;
      for (final n in p.nodes) {
        if (n is BoxRecord &&
            n.typeId == stewardInboxTypeId &&
            seen.add('${p.id}|${n.id}')) {
          inboxes.add((p.id, n.id, p));
        }
      }
    }
    // Decoded only where its type is available, at a version this build
    // reads, not conflicted (invariant 2, 0166).
    ({String page, String box, StewardInboxData data})? inbox;
    if (inboxes.length == 1) {
      final (page, box, p) = inboxes.single;
      final read = _stewardInboxIn(p, box);
      if (read != null) inbox = (page: page, box: box, data: read.data);
    }
    var guarded = 0;
    for (final id
        in _loc.entries.where((e) => e.value == binderPath).map((e) => e.key)) {
      if (!stewardReaches(aiAccessFor(id).value)) guarded++;
    }
    final view = StewardView(
      binderPath: binderPath,
      binderId: inputs.binder.id,
      effective: effective,
      settings: inputs.binder.steward,
      inbox: inbox,
      inboxes: [for (final (p, b, _) in inboxes) (p, b)],
      skipped: _stewardSkipped[binderPath],
      guardedPages: guarded,
    );
    if (_disposed) return null;
    // The binder listed at this path now is the one that was read: a binder
    // replaced while the files were read (removed, another added at the same
    // path) never has the old one's view stored under it.
    if (_inboxBinderId(binderPath) != inputs.binder.id) return null;
    _stewardViews[binderPath] = view;
    _stewardBadges[binderPath] = (
      count: inbox?.data.openCountAt(DateTime.now()) ?? 0,
      warn: _stewardWarns(inputs.binder, effective),
    );
    _stewardDeferTimer(binderPath, inbox?.data);
    notifyListeners();
    if (settle) unawaited(_stewardSettle(binderPath, view));
    return view;
  }

  // [stewardView] for what the user does: a binder that can't be read now (its drive
  // is silent, 0316) is refused, never taken for one that has no steward or inbox.
  Future<StewardView> _stewardViewNow(String binderPath) async =>
      await stewardView(binderPath, settle: false) ?? (throw const NotebookException(binderUnreadableNowMessage));

  // A page file's known text changed (a save, a publish, a link write, a
  // reading after sync): when it held or holds an inbox, a binder whose steward
  // was read is read again, so the badge and Binder settings follow it.
  void _stewardFileChanged(String key) {
    if (_disposed || _stewardViews.isEmpty) return;
    final before = _known[key];
    scheduleMicrotask(() {
      if (_disposed) return;
      bool inbox(String? t) => t != null && t.contains('"$stewardInboxTypeId"');
      if (!inbox(before) && !inbox(_known[key])) return;
      for (final path in _stewardViews.keys.toList()) {
        if (key.startsWith('${Notebook._key(path)}/')) {
          _stewardRefreshSoon(path);
        }
      }
    });
  }

  /// Test seam: when a test sets it, the binder paths a saved change or deferral asked to read again.
  static List<String>? refreshedForTest;

  // Binder [path]'s steward read again shortly, once for a burst of changes.
  // [settle]: what it finds owed is landed too.
  void _stewardRefreshSoon(String path, [String? slot, bool settle = false]) {
    refreshedForTest?.add(path);
    final k = slot ?? path;
    _stewardRefreshTimers.remove(k)?.cancel();
    _stewardRefreshTimers[k] = Timer(const Duration(milliseconds: 100), () {
      _stewardRefreshTimers.remove(k);
      if (_disposed) return;
      _spawnOutside(
        () => unawaited(
          _track('steward reading of $path', () async {
            try {
              await stewardView(path, settle: settle);
            } on Object catch (e) {
              debugPrint('Reading the steward of $path failed: $e');
            }
          }()),
        ),
      );
    });
  }

  // The badge counts an entry again once its deferral runs out: read again
  // then.
  void _stewardDeferTimer(String path, StewardInboxData? inbox) {
    final k = 'defer:$path';
    _stewardRefreshTimers.remove(k)?.cancel();
    final now = DateTime.now().toUtc();
    DateTime? next;
    for (final e in inbox?.entries ?? const <StewardEntry>[]) {
      final until = e.deferUntil;
      if (e.status != 'open' || until == null || !until.isAfter(now)) continue;
      if (next == null || until.isBefore(next)) next = until;
    }
    if (next == null) return;
    _stewardRefreshTimers[k] = Timer(next.difference(now) + const Duration(milliseconds: 20), () {
      _stewardRefreshTimers.remove(k);
      if (!_disposed) _stewardRefreshSoon(path, k);
    });
  }

  bool _stewardWarns(Binder binder, EffectiveSteward e) {
    final codes =
        e is StewardInBinder &&
        e.data.codes.any((c) => !e.data.revoked.contains(c.id));
    return codes &&
        !stewardReaches(effectiveAiAccess(const [], binder: binder).value);
  }

  /// The badge of binder [binderPath] as last read: the open, undeferred
  /// entries of its inbox, and whether a connected steward can't reach it
  /// (Guarded).
  ({int count, bool warn}) stewardBadgeOf(String binderPath) =>
      _stewardBadges[binderPath] ?? (count: 0, warn: false);

  /// The undismissed missed approvals that belong to binder [binderPath]: those
  /// about the binder itself (its Organize codes included), a page of it or a box
  /// on one (the entry's page hint). Device-local: not inbox entries (task 6).
  List<AiActivityEntry> missedApprovalsOf(String binderPath) {
    final service = aiAccess;
    if (service == null) return const [];
    final id = _binders[binderPath]?.saved?.id;
    return [
      for (final e in service.missedApprovals)
        if (switch (e.target.kind) {
          AiCodeTargetKind.binder => id != null && e.target.id == id,
          AiCodeTargetKind.page => _loc[e.target.id] == binderPath,
          AiCodeTargetKind.box => e.target.page != null && _loc[e.target.page] == binderPath,
          null => false,
        })
          e,
    ];
  }

  /// What the steward box [boxId] on the open page shows instead of its
  /// settings, or null (see [StewardActions.movedToBinderSettings]).
  String? stewardBoxMovedText(String boxId) {
    final c = _current;
    final loc = c == null ? null : _loc[c.page.id];
    final s = loc == null ? null : _binders[loc];
    final b = s?.saved ?? s?.binder;
    if (b == null || !b.hasStewardMember) return null;
    return b.steward?.migratedFrom?.box == boxId
        ? stewardMovedBoxText
        : stewardForeignBoxText;
  }

  // What an evaluation finds owed, each its own change, never awaited by the
  // caller; one at a time per binder.
  // Whether the copies' notes restrict [st] further (a merge would change it).
  bool _stewardNotesRestrict(StewardSettings st, List<StewardCopyNote> notes) {
    for (final n in notes) {
      if (n.stewardId != st.id) continue;
      if (n.revoked.any((r) => !st.data.revoked.contains(r))) return true;
      if (n.closedOff && st.data.closedWrites) return true;
    }
    return false;
  }

  // The copies as listed, to tell a changed list from the same one.
  String _stewardCopiesSig(List<BinderCopy> copies) => [
    for (final c in copies) '${c.path}:${c.bytes == null ? -1 : Object.hashAll(c.bytes!)}',
  ].join('|');

  // Copies were listed: a counting steward copy is merged into the binder file
  // (rule 2), through a reading that lands what is owed.
  void _stewardCopiesListed(BinderSection s) {
    if (_disposed || !s.available) return;
    _trackerCopiesListed(s);
    final b = s.saved ?? s.binder;
    if (b == null || !b.hasStewardMember) return;
    if (!s.copies.any((c) => isStewardCopyName(c.name))) return;
    final path = s.path;
    _spawnOutside(
      () => unawaited(
        _track('steward copies of $path', () async {
          try {
            await stewardView(path);
          } on Object catch (e) {
            debugPrint('Reading the steward of $path failed: $e');
          }
        }()),
      ),
    );
  }

  // Ends when what [view] finds owed is landed, or wasn't.
  Future<void> _stewardSettle(String binderPath, StewardView view) async {
    if (_stewardSettling.contains(binderPath) || _disposed) return;
    final e = view.effective;
    final merge =
        e is StewardInBinder && _stewardNotesRestrict(e.stored, e.notes);
    final mirror =
        e is StewardInBinder &&
        e.box.isNotEmpty &&
        (e.mirrorPending || _stewardSwitchOwed(e));
    final owed = e is StewardInBinder && (e.retiredButPresent || merge || mirror);
    final unsure = NotebookSteward._settleUnsure[this] ??= {};
    if (!owed) {
      unsure.remove(binderPath);
      return;
    }
    // Published in doubt for these very changes: not written again by itself
    // (each try leaves a copy, and listing it reads the steward again). Until
    // something else is owed, a reading finds them in the file, or the app starts
    // again; the copies' restrictions count at each reading meanwhile.
    final what = [
      if (merge) ...{
        for (final n in e.notes)
          if (n.stewardId == e.stored.id) ...[
            for (final r in n.revoked)
              if (!e.stored.data.revoked.contains(r)) r,
            if (n.closedOff && e.stored.data.closedWrites) 'closed',
          ],
      }.toList()..sort(),
      if (e.retiredButPresent) '|present',
      if (mirror) '|mirror',
    ].join(',');
    if (unsure[binderPath] == what) return;
    NotebookSteward.settleRunsForTest++;
    _stewardSettling.add(binderPath);
    await _spawnOutside(
      () => _track('steward settle of $binderPath', () async {
        try {
          final s = _stewardSection(binderPath);
          if (s == null) return;
          if (merge) await _stewardMergeCopies(s, e.notes);
          if (e.retiredButPresent) {
            await _stewardChange(s, (b) {
              final st = b.steward;
              final from = st?.migratedFrom;
              if (st == null || from == null || !from.retired) return b;
              return b.withSteward(
                st.withMigratedFrom(from.withRetired(false)).json,
              );
            });
          }
          if (mirror) await _stewardMirror(binderPath);
          unsure.remove(binderPath);
        } on Object catch (x) {
          if (x is NotebookException && x.message == '$binderUnconfirmedText.') unsure[binderPath] = what;
          debugPrint('Settling the steward of $binderPath failed: $x');
        } finally {
          _stewardSettling.remove(binderPath);
        }
      }()),
    );
  }

  // Writing the binder file ---------------------------------------------------

  // One binder change, under the folder's lock, outside the save chain: the
  // binder file read, [apply] reapplied to those bytes, published if unchanged
  // (0131, 0200). Throws a NotebookException with the refusal.
  Future<Binder> _stewardChangeNow(
    BinderSection s,
    Binder Function(Binder onDisk) apply,
  ) async {
    final path = s.path;
    final id = _binderIds[Notebook._key(path)] ?? s.saved?.id;
    if (id == null || !s.available || _isLocked(path) || _pullOnly(path)) {
      throw const NotebookException("The binder file can't be written now.");
    }
    final delta = BinderDelta(
      binderId: id,
      apply: apply,
      kind: BinderDeltaKind.setting,
      expect: captureCoordinationCheck([path]),
    );
    Object? outcome;
    await _lockRunUngated(Directory(path), () async {
      final store = _binderStore(Directory(path));
      final r = await store.update(delta);
      switch (r) {
        case BinderUpdated():
          _written(store, r);
          if (identical(_binders[path], s) && s.available) {
            s.saved = r.binder;
            if (r.wrote) s.lastEdited = now();
            _recompute(s);
          }
          outcome = r.binder;
        case BinderRefused(:final reason):
          outcome = NotebookException(
            reason.endsWith('.') ? reason : '$reason.',
          );
      }
      final kept = [
        ...r.kept,
        ...await _removeTemps(store, Notebook._key(path), delta),
      ];
      if (kept.isNotEmpty || s.copies.isNotEmpty) {
        await _listCopiesLocked(s, store);
      }
    });
    notifyListeners();
    final o = outcome;
    if (o is NotebookException) throw o;
    return o! as Binder;
  }

  // [_stewardChangeNow] on the save chain.
  Future<Binder> _stewardChange(
    BinderSection s,
    Binder Function(Binder onDisk) apply,
  ) => _afterSaves(
    () => _stewardChangeNow(s, apply),
    what: 'binder steward change of ${s.path}',
  );

  // The settings changed by [change] (an absent member is new settings with id
  // [freshId], when given; else nothing changes).
  Future<Binder> _stewardSettingsChange(
    BinderSection s,
    StewardSettings Function(StewardSettings st) change, {
    String? freshId,
  }) async {
    final out = await _stewardChange(s, (b) {
      final st =
          b.steward ??
          (freshId == null || b.hasStewardMember
              ? null
              : StewardSettings.fresh(freshId));
      if (st == null) return b;
      return b.withSteward(change(st).json);
    });
    // What Binder settings shows follows the saved settings.
    await stewardView(s.path, settle: false);
    return out;
  }

  BinderSection _stewardWritable(String binderPath) {
    final s = _stewardSection(binderPath);
    if (s == null || !s.available || s.binder == null) {
      throw const NotebookException('That binder is not available.');
    }
    if (_pullOnly(binderPath)) {
      throw NotebookException(pullOnlyMessageFor(binderPath));
    }
    if (_isLocked(binderPath)) {
      throw const NotebookException("The binder file can't be written now.");
    }
    return s;
  }

  // Migration -------------------------------------------------------------------

  /// Migrates binder [binderPath]'s steward box into its binder file (only
  /// the binder file is written; the box is never written or deleted). Null:
  /// done, or nothing to migrate; else why it was skipped (Connect is refused
  /// then). A second run writes nothing.
  Future<String?> migrateSteward(String binderPath) async {
    final s = _stewardSection(binderPath);
    if (s == null ||
        !s.available ||
        _pullOnly(binderPath) ||
        _isLocked(binderPath)) {
      return null;
    }
    String? why;
    for (var attempt = 0; attempt < 3; attempt++) {
      final inputs = await _stewardInputs(s);
      if (inputs == null) return binderUnreadableNowMessage; // it may hold a box to migrate
      final binder = inputs.binder;
      final boxes = stewardBoxesIn(inputs.files);
      final member = binder.steward;
      final target = member?.migratedFrom?.box ?? member?.id;
      final mine = [
        for (final b in boxes)
          if (member == null || b.box.id == target) b,
      ];
      if (mine.isEmpty) {
        why = null;
        break;
      }
      if ({for (final b in mine) b.box.id}.length > 1) {
        why = 'This binder has two steward boxes. Delete one first.';
        break;
      }
      if (mine.any((b) => !b.typeAllowed)) {
        why = 'Steward boxes are not allowed on the steward box\'s page.';
        break;
      }
      if (mine.any((b) => b.box.isConflicted)) {
        why = 'The steward box has a conflict. Choose a version first.';
        break;
      }
      if (mine.any((b) => b.versionRefused)) {
        why = stewardVersionRefusedText;
        break;
      }
      if (mine.any((b) => blocksAiWrite(b.box))) {
        why = 'The steward box has another version that can\'t be read here, so its settings can\'t be moved yet.';
        break;
      }
      if (mine.any((b) => b.box.dataVersion > stewardBoxVersion)) {
        why = 'The steward box was made by a newer version of Noted.';
        break;
      }
      final versions = <StewardBoxData>[];
      for (final b in mine) {
        versions.addAll(stewardBoxVersionsOf(b.box).versions);
      }
      if (versions.isEmpty) {
        why = "The steward box can't be read.";
        break;
      }
      final boxId = mine.first.box.id;
      try {
        await _stewardChange(s, (b) {
          final next = stewardMigration(
            existing: b.stewardJson,
            boxId: boxId,
            versions: versions,
          );
          return next == null ? b : b.withSteward(next);
        });
        why = null;
        break;
      } on NotebookException catch (e) {
        why = e.message;
        if (!e.message.contains('keeps changing')) break;
        if (attempt == 2) why = 'The binder file is busy; try again.';
      }
    }
    if (why == null) {
      _stewardSkipped.remove(binderPath);
    } else {
      _stewardSkipped[binderPath] = why;
    }
    notifyListeners();
    return why;
  }

  // Whether the open page [id] holds a steward box that its binder's file has no
  // settings for yet.
  bool _stewardBoxWaits(String id) {
    final loc = _loc[id];
    final c = _current;
    if (loc == null || _binders[loc] == null || c == null || c.page.id != id) {
      return false;
    }
    // Once the binder file has steward settings the box is the migrated one
    // (its restrictions apply at each reading) or a foreign one: nothing to do.
    final s = _binders[loc]!;
    if ((s.saved ?? s.binder)?.hasStewardMember ?? true) return false;
    return c.page.nodes.any(
      (n) =>
          n is BoxRecord &&
          (n.typeId == stewardBoxTypeId || n.typeId == stewardInboxTypeId),
    );
  }

  // The open page [id] holds a steward box: its binder migrates (binder file
  // only), never awaited by the open.
  void _stewardAfterOpen(String id) {
    if (!_stewardBoxWaits(id)) return;
    final loc = _loc[id]!;
    _spawnOutside(
      () => unawaited(
        _track('steward migration of $loc', () async {
          try {
            await migrateSteward(loc);
            await stewardView(loc);
          } on Object catch (e) {
            debugPrint('Migrating the steward of $loc failed: $e');
          }
        }()),
      ),
    );
  }

  // After a load: each binder whose file has steward settings is read, which
  // retries pending mirrors, clears `retired` on a present box and fills the
  // badge; never awaited by the load.
  void _stewardAfterLoad() {
    for (final s in _binders.values.toList()) {
      final b = s.saved ?? s.binder;
      if (b == null || !b.hasStewardMember || !s.available) continue;
      final path = s.path;
      // On the save chain, so a flush waits for the reading; what it finds owed
      // is landed outside it.
      _spawnOutside(
        () => unawaited(
          _afterSaves(() async {
            if (_disposed) return;
            try {
              await stewardView(path);
            } on Object catch (e) {
              debugPrint('Reading the steward of $path failed: $e');
            }
          }, what: 'steward check of $path'),
        ),
      );
    }
  }

  /// Binder settings opened: migrate, then read the steward (and land what is
  /// owed).
  Future<StewardView?> prepareStewardSettings(String binderPath) =>
      _track('steward settings of $binderPath', () async {
        binderPath = _whereNow(binderPath);
        await migrateSteward(binderPath);
        return stewardView(binderPath);
      }());

  // Connect, Revoke, closed writes ----------------------------------------------

  /// Connect: issues an Organize code labelled [label] into binder
  /// [binderPath]'s steward settings (its hash only, bound to `steward.id` and
  /// the binder), migrating a steward box first; a binder that never had one
  /// gets a fresh id. Creates the inbox if the binder has none. Returns the
  /// code, shown once, only after the binder file holds it.
  Future<String> connectBinderSteward(
    String binderPath,
    String label, {
    DateTime? expires,
  }) async {
    final s = _stewardWritable(binderPath);
    final skipped = await migrateSteward(binderPath);
    if (skipped != null) throw NotebookException(skipped);
    final view = await _stewardViewNow(binderPath);
    final e = view.effective;
    if (e is StewardBlocked) throw NotebookException(e.reason);
    if (e is StewardSwitchedOff) {
      throw const NotebookException(
        'Steward boxes are not allowed in this binder.',
      );
    }
    if (e is StewardInBinder && e.deletedByOlder) {
      throw const NotebookException(
        'The steward box was deleted by an older version of Noted. Reconnect first.',
      );
    }
    final token = newAiToken();
    final name = label.trim().isEmpty ? 'Steward' : label.trim();
    final binderId = s.binder!.id;
    // A steward whose every code was revoked has ended (task 4b): the next
    // Connect makes a new steward in the same binder change, with a fresh id
    // and no `migratedFrom`; its boxes are orphans until reassigned.
    final fresh = newId();
    await _stewardSettingsChange(s, (st) {
      final next = st.heldCodes(binderId).isNotEmpty && !st.hasLiveCode(binderId)
          ? st.endedFor(fresh)
          : st;
      return next.withCode(
        StewardCode.entry(
          id: token.id,
          label: name,
          hash: token.hash,
          created: DateTime.now(),
          expires: expires,
          binder: binderId,
          box: next.id,
        ),
      );
    }, freshId: newId());
    final landed = _stewardSection(binderPath)?.saved?.steward?.data
        .code(token.id);
    if (landed == null) {
      throw const NotebookException(
        "The binder file couldn't be written, so no code was made.",
      );
    }
    if (view.inboxes.isEmpty) {
      try {
        await createStewardInbox(binderPath);
      } on NotebookException catch (x) {
        debugPrint('Creating the steward inbox failed: ${x.message}');
      }
    }
    await stewardView(binderPath);
    return token.token;
  }

  /// Replace (task 4b): one binder change adds a code for the steward that
  /// holds [codeId] and tombstones [codeId]; then one write of this machine's
  /// store approves the new code, copies the confirmed levels and drops the old
  /// row. The steward, its boxes and their levels are unchanged, and the old
  /// code is refused everywhere. Returns the new code, shown once, only after
  /// the binder file holds it.
  Future<String> replaceBinderSteward(
    String binderPath,
    String codeId,
    String label, {
    DateTime? expires,
  }) async {
    final s = _stewardWritable(binderPath);
    final binderId = s.binder!.id;
    final before = s.saved?.steward;
    if (before == null || !before.ref(binderId).live.contains(codeId)) {
      throw const NotebookException('That code is not a live code of the steward.');
    }
    final token = newAiToken();
    final name = label.trim().isEmpty ? 'Steward' : label.trim();
    (_stewardRevoking[binderId] ??= {}).add(codeId);
    _stewardNotRevoked.remove(codeId);
    notifyListeners();
    try {
      await _stewardSettingsChange(s, (st) {
        if (!st.ref(binderId).live.contains(codeId)) return st;
        return st
            .withCode(
              StewardCode.entry(
                id: token.id,
                label: name,
                hash: token.hash,
                created: DateTime.now(),
                expires: expires,
                binder: binderId,
                box: st.id,
              ),
            )
            .withRevoked([codeId]);
      });
    } on NotebookException catch (e) {
      _stewardNotRevoked[codeId] = e.message;
      rethrow;
    } finally {
      _stewardRevoking[binderId]?.remove(codeId);
      notifyListeners();
    }
    final landed = _stewardSection(binderPath)?.saved?.steward;
    if (landed == null ||
        !landed.data.revoked.contains(codeId) ||
        landed.data.code(token.id) == null) {
      throw const NotebookException(
        "The binder file couldn't be written, so no code was made.",
      );
    }
    // The new code needs this machine's approval, which a crash before this
    // write leaves to be asked once; the old code is already refused.
    try {
      // The old code is revoked and saved: its aliases go, by code id (0272).
      aiAccess?.removeAliasesOf([codeId]);
      aiAccess?.store.replaceStewardCode(
        oldCode: codeId,
        newCode: token.id,
        binder: binderId,
        steward: landed.ref(binderId),
        closedWrites: landed.data.closedWrites,
      );
    } on Object {
      // The new code asks once.
    }
    await _stewardMirror(binderPath);
    await stewardView(binderPath);
    return token.token;
  }

  /// The codes being revoked now in binder [binderId] (refused over the link
  /// from the click).
  Set<String> stewardRevoking(String binderId) =>
      _stewardRevoking[binderId] ?? const {};

  /// Closed writes being turned off now in binder [binderId] (pending).
  bool stewardClosingOff(String binderId) =>
      _stewardClosingOff.contains(binderId);

  /// Why Revoke of code [codeId] wasn't saved, if it wasn't.
  String? stewardNotRevoked(String codeId) => _stewardNotRevoked[codeId];

  /// Revoke: from the click the running app refuses [codeId] over the link
  /// (pending); the binder change adds the tombstone; then the mirror writes
  /// it into the migrated box for older builds. A refused change drops the
  /// pending entry and says why.
  Future<void> revokeBinderSteward(String binderPath, String codeId) async {
    final s = _stewardWritable(binderPath);
    final binderId = s.binder!.id;
    (_stewardRevoking[binderId] ??= {}).add(codeId);
    _stewardNotRevoked.remove(codeId);
    notifyListeners();
    try {
      await _stewardSettingsChange(s, (st) => st.withRevoked([codeId]));
    } on NotebookException catch (e) {
      _stewardNotRevoked[codeId] = e.message;
      rethrow;
    } finally {
      _stewardRevoking[binderId]?.remove(codeId);
      notifyListeners();
    }
    try {
      aiAccess?.removeAliasesOf([codeId]);
      aiAccess?.store.dropStewardApproval(codeId);
    } on Object {
      // The tombstone refuses the code already.
    }
    await _stewardMirror(binderPath);
  }

  /// Turns writes while Noted is closed on or off. Off is pending from the
  /// click and mirrored into the migrated box; on is not mirrored. This
  /// machine's approved codes count as approved under the new value.
  Future<void> setBinderStewardClosedWrites(
    String binderPath,
    bool value,
  ) async {
    final s = _stewardWritable(binderPath);
    final binderId = s.binder!.id;
    final choice = _stewardClosedChoice[binderId] = (_stewardClosedChoice[binderId] ?? 0) + 1;
    if (!value) {
      _stewardClosingOff.add(binderId);
      _approveBinderClosedWrites(binderPath, binderId, false);
    }
    notifyListeners();
    try {
      await _stewardSettingsChange(s, (st) => st.withClosedWrites(value));
    } finally {
      // An Off chosen after this one still waits.
      if (_stewardClosedChoice[binderId] == choice) _stewardClosingOff.remove(binderId);
      notifyListeners();
    }
    // Chosen again while it was saved: that holds.
    if (_stewardClosedChoice[binderId] == choice) _approveBinderClosedWrites(binderPath, binderId, value);
    if (!value) await _stewardMirror(binderPath);
  }

  // This machine's approved codes of the steward in the binder file count as
  // approved under [value].
  void _approveBinderClosedWrites(String binderPath, String binderId, bool value) {
    final store = aiAccess?.store;
    final st = _stewardSection(binderPath)?.saved?.steward;
    if (store != null && st != null) {
      for (final code in st.data.codes) {
        try {
          if (store.read().stewardApproval(code.id)?.isApproved ?? false) {
            store.approveSteward(
              code.id,
              binder: binderId,
              box: st.id,
              closedWrites: value,
            );
          }
        } on Object {
          // Asked again on the next write: the safe side.
        }
      }
    }
  }

  /// Sets the rules the steward follows.
  Future<void> setStewardRules(
    String binderPath,
    Map<String, Object?> rules,
  ) async {
    await _stewardSettingsChange(
      _stewardWritable(binderPath),
      (st) => st.withRules(rules),
      freshId: newId(),
    );
  }

  /// Fills the steward rules of the binder at [binderPath] with [text], for a
  /// page made from a bundled template (design 2026-12-13-01, B8). One binder
  /// change, reapplied to the bytes read: the rules are written only while they
  /// are still empty there, and only when the binder already has readable
  /// steward settings. No `steward` member is ever made for it, and rules that
  /// are there are never replaced. Returns whether the rules were filled; a
  /// refusal or failure returns false (the page it is for stays).
  Future<bool> fillStewardRulesIfEmpty(String binderPath, String text) async {
    try {
      final s = _stewardSection(binderPath);
      if (s == null || s.saved?.steward == null) return false;
      Map<String, Object?>? written;
      final out = await _stewardSettingsChange(s, (st) {
        // Each try: decided on the settings of the bytes just read.
        written = null;
        if (!stewardRulesAreEmpty(st.data.rules)) return st;
        final next = st.withRules(stewardRulesDocumentOf(text));
        written = next.data.rules;
        return next;
      });
      // A later try may have found no steward settings (this isn't asked
      // then): only the binder of the try that finished says what was filled.
      final rules = out.steward?.data.rules;
      return written != null && rules != null && jsonEncode(rules) == jsonEncode(written);
    } on Object catch (e) {
      debugPrint('Filling the steward rules of $binderPath failed: $e');
      return false;
    }
  }

  /// Sets the default level ("Apply to existing boxes" writes it).
  Future<void> setStewardDefaultLevel(
    String binderPath,
    StewardLevel level,
  ) async {
    await _stewardSettingsChange(
      _stewardWritable(binderPath),
      (st) => st.withDefaultLevel(level),
      freshId: newId(),
    );
  }

  /// Sets one curation setting (`stage`, `stageClose`, `layout`, `rollover`).
  Future<void> setStewardCuration(
    String binderPath,
    String key,
    Object? value,
  ) async {
    await _stewardSettingsChange(
      _stewardWritable(binderPath),
      (st) => st.withCuration(key, value),
      freshId: newId(),
    );
  }

  /// Reconnect after an older build deleted the steward box (B3): one binder
  /// change revokes every existing code, turns closed writes off and marks the
  /// box retired; the user then connects anew.
  Future<void> reconnectSteward(String binderPath) async {
    await _stewardSettingsChange(_stewardWritable(binderPath), (st) {
      var next = st
          .withRevoked([for (final c in st.data.codes) c.id])
          .withClosedWrites(false);
      final from = next.migratedFrom;
      if (from != null) next = next.withMigratedFrom(from.withRetired(true));
      return next;
    });
    await stewardView(binderPath);
  }

  /// "Use its rules": the rules an older build wrote in the migrated box
  /// become the settings' rules.
  Future<void> useOlderStewardRules(String binderPath) async {
    final view = await _stewardViewNow(binderPath);
    final d = view.inBinder?.boxData;
    if (d == null) {
      throw const NotebookException("The steward box can't be read.");
    }
    await _stewardSettingsChange(_stewardWritable(binderPath), (st) {
      final from = st.migratedFrom;
      var next = st.withRules(d.rules);
      if (from != null) {
        next = next.withMigratedFrom(
          StewardMigratedFrom({
            ...from.json,
            'rulesHash': stewardRulesHash(d.rules),
          }),
        );
      }
      return next;
    });
    await stewardView(binderPath);
  }

  // Copies (rule 2, B7) -----------------------------------------------------------

  Future<void> _stewardMergeCopies(
    BinderSection s,
    List<StewardCopyNote> notes,
  ) async {
    await _stewardChange(s, (b) {
      var st = b.steward;
      if (st == null) return b;
      for (final n in notes) {
        if (n.stewardId == st!.id) {
          st = st.restricted(revoked: n.revoked, closedOff: n.closedOff);
        }
      }
      return b.withSteward(st!.json);
    });
  }

  /// What a binder-file copy holds for the steward, for the copies list: a
  /// sentence, or null.
  String? stewardCopyNoteOf(BinderSection s, BinderCopyRow row) {
    if (!isStewardCopyName(row.name)) return null;
    final copy = stewardCopyOf(row.path, row.bytes);
    final b = copy.binder;
    final id = (s.saved ?? s.binder)?.id;
    if (b == null) {
      return copy.binderId != null && copy.binderId != id
          ? null
          : 'The steward is blocked until this copy can be read or is deleted.';
    }
    if (b.id != id) return null;
    final st = b.steward;
    if (st == null) {
      return b.hasStewardMember
          ? 'The steward is blocked until this copy can be read or is deleted.'
          : null;
    }
    final parts = [
      if (!st.data.closedWrites) 'This copy turns closed writes off.',
      if (st.data.revoked.isNotEmpty)
        'This copy revokes ${st.data.revoked.length == 1 ? 'a code' : '${st.data.revoked.length} codes'}.',
    ];
    if (parts.isEmpty) return null;
    return '${parts.join(' ')} Delete it after the merge to clear it.';
  }

  // Before a counting copy is deleted its restrictions are merged into the
  // binder file; the delete is refused until that landed (B7).
  Future<void> _stewardBeforeCopyDelete(
    String binderPath,
    String copyPath,
    List<int>? bytes,
  ) async {
    if (!isStewardCopyName(copyPath.split(RegExp(r'[\\/]')).last)) return;
    final s = _stewardSection(binderPath);
    final copy = stewardCopyOf(copyPath, bytes);
    final b = copy.binder;
    final id = (s?.saved ?? s?.binder)?.id;
    if (s == null || b == null || b.id != id || !b.hasStewardMember) return;
    final st = b.steward;
    if (st == null) return;
    final note = StewardCopyNote(
      copyPath,
      st.id,
      st.data.revoked,
      !st.data.closedWrites,
    );
    if (note.revoked.isEmpty && !note.closedOff) return;
    final saved = s.saved ?? s.binder;
    if (saved?.hasStewardMember != true) {
      throw const NotebookException(
        "Open Binder settings first: this copy's steward settings must be merged before it is deleted.",
      );
    }
    try {
      await _stewardMergeCopies(s, [note]);
    } on NotebookException catch (e) {
      throw NotebookException(
        "The copy's steward settings couldn't be merged, so it was kept. ${e.message}",
      );
    }
  }

  // The mirror (older builds) -----------------------------------------------------

  // Step (c) is owed: the migrated box's saved switch is off while
  // `migratedFrom.closedWrites` still says on (a crash after (b)).
  bool _stewardSwitchOwed(StewardInBinder e) {
    final from = e.stored.migratedFrom;
    if (from == null || !from.closedWrites || e.data.closedWrites) return false;
    // Only boxes whose type is allowed are decoded; none such: not owed.
    final allowed = [
      for (final b in e.box)
        if (b.typeAllowed) b,
    ];
    if (allowed.isEmpty) return false;
    for (final b in allowed) {
      final main = stewardBoxVersionsOf(b.box).versions.firstOrNull;
      if (main == null || main.closedWrites) return false;
    }
    return true;
  }

  /// Test seam: when set, the mirror's box write (b) is reported as not
  /// published, as when the page refused it.
  static bool Function()? mirrorRefusedForTest;

  /// Test seam: how many settle passes ran.
  static int settleRunsForTest = 0;

  // What each binder's last settle published in doubt, by its path: held per
  // notebook, never saved.
  static final Expando<Map<String, String>> _settleUnsure = Expando();

  /// Binder [path] left the list of [nb]: what was in doubt for it goes.
  static void settleUnsureForget(Notebook nb, String path) => _settleUnsure[nb]?.remove(path);

  // Mirrors the settings' tombstones and closed writes off into the migrated
  // box (b), then records its switch (c), only once (b) landed or wasn't
  // needed. Never into a conflicted, newer-version, foreign or type-disallowed
  // box: that waits.
  Future<void> _stewardMirror(String binderPath) async {
    final view = await stewardView(binderPath, settle: false);
    final e = view?.inBinder;
    final s = _stewardSection(binderPath);
    if (e == null || s == null) return;
    if (!e.mirrorPending && !_stewardSwitchOwed(e)) return;
    final target = e.box
        .where(
          (b) =>
              b.typeAllowed &&
              !blocksAiWrite(b.box) &&
              b.box.dataVersion == stewardBoxVersion,
        )
        .firstOrNull;
    if (target == null) return;
    final pageId = target.pageId;
    final loc = _loc[pageId];
    if (loc != s.path) return;
    final revoked = e.data.revoked;
    final closedOff = !e.data.closedWrites;
    var needed = false;
    final landed = await _stewardPublishBox(loc!, pageId, target.box.id, (live) {
      if (live is! StewardBoxData) return null;
      var next = live.withRevoked(revoked);
      if (closedOff && next.closedWrites) next = next.withClosedWrites(false);
      if (stewardJsonEquals(next.json, live.json)) return null;
      needed = true;
      return (mirrorRefusedForTest?.call() ?? false) ? null : next;
    });
    if (landed == null || needed && !landed) return; // (c) waits for (b)
    // (c) The box's switch as written.
    await _stewardSettingsChange(s, (st) {
      final from = st.migratedFrom;
      if (from == null || !closedOff || !from.closedWrites) return st;
      return st.withMigratedFrom(from.withClosedWrites(false));
    });
  }

  // A write to box [boxId] on page [pageId] through the publish-first page
  // write (0249): the page file is changed and published, then a page on
  // screen takes it in by its three-way merge; never an undo step. [change]
  // gets the box's decoded data and returns the new data, or null for none.
  // Whether it changed; null when the box was refused or couldn't be written.
  Future<bool?> _stewardPublishBox(
    String loc,
    String pageId,
    String boxId,
    Object? Function(Object? data) change,
  ) async {
    if (_current?.page.id == pageId) await _flushSaves();
    bool? changed;
    final published = await _stewardPublishPage(loc, pageId, (p) {
      changed = null;
      final b = p.node(boxId);
      if (b is! BoxRecord || blocksAiWrite(b) || b.isSealed || isEncryptedBox(b)) return null;
      if (!effectiveBoxTypeAllowed(b.typeId, [
        p.meta,
        ..._metaChain(p.id).skip(1),
      ], binder: _binderOf(p.id)).allowed) {
        return null;
      }
      final r = modules.codecs.resolve(b);
      if (r is! LiveBox) return null;
      final next = change(r.data);
      changed = next != null;
      if (next == null) return null;
      return p.replaceNode(
        commitBox(b, r.codec, next, device: deviceName, at: now().millisecondsSinceEpoch, keepStored: true),
      );
    });
    return published != null || changed == false ? changed : null;
  }

  // The page [pageId] changed by [change] through the publish-first page write
  // (0249): the file is read, changed and published if unchanged, then a page
  // on screen takes it in by its three-way merge; never an undo step. Null:
  // [change] made none.
  Future<NotedPage?> _stewardPublishPage(
    String loc,
    String pageId,
    NotedPage? Function(NotedPage p) change, {
    AiLinkCode? Function()? authorize,
  }) async {
    if (_current?.page.id == pageId) await _flushSaves();
    final published = await _updateClosedPage(
      loc,
      pageId,
      change,
      adoptMeta: false,
      authorize: authorize,
      inTime: true,
    );
    if (published == null) return null;
    final c = _current;
    if (c != null && c.page.id == pageId) {
      final key = Notebook._key(_storeOf(loc).pathFor(pageId));
      _known[key] ??= writePage(published);
      _absorbKnown(key, c);
    }
    _touch(loc);
    return published;
  }

  // The retire (rule 4, B4) ---------------------------------------------------------

  // Before pages [pageIds] of [loc] are deleted or moved out of the binder:
  // when one holds the migrated box, one binder change merges its
  // restrictions and sets `retired`. An unreadable page among those refuses.
  // On the save chain the box is read again: a revocation or an encryption
  // mark may arrive while the change waits. What any reading restricts counts,
  // [seen] (versions of the box the caller read) included.
  Future<void> _stewardBeforeRemoving(
    String loc,
    Iterable<String> pageIds, {
    String? onlyBox,
    bool nowOnChain = false,
    List<StewardBoxData> seen = const [],
  }) async {
    final s = _binders[loc];
    final b = s?.saved ?? s?.binder;
    final from = b?.steward?.migratedFrom;
    // Done even when `retired` is already set: a delete, Undo and a second
    // delete must still merge what only the box holds.
    if (s == null || b == null || from == null) return;
    if (onlyBox != null && onlyBox != from.box) return;
    final ids = pageIds.toSet();
    // Read before the chain: a page without the box waits for no save.
    final first = await _stewardVersionsOn(s, from.box, ids);
    final read = [...seen, ...?first];
    final r = stewardBoxRestrictions(read, baselineClosedWrites: true);
    if (first == null && r.revoked.isEmpty && !r.closedOff) return;
    // Gone or not readable since a reading: what it restricted stays, should an older
    // version come back. `retired` stays as it is: nobody retired the box now.
    Future<void> retire(List<StewardBoxData>? now) => _stewardRetireNow(s, from.box, [...read, ...?now], gone: now == null);
    if (nowOnChain) return retire(first);
    await _afterSaves(() async {
      try {
        await retire(await _stewardVersionsOn(s, from.box, ids));
      } on NotebookException {
        await retire(null);
        rethrow;
      }
    }, what: 'binder steward change of ${s.path}');
  }

  // Every version of the migrated box [box] as saved now, or null when it is
  // on none of the pages [ids]. Throws when that can't be told.
  Future<List<StewardBoxData>?> _stewardVersionsOn(BinderSection s, String box, Set<String> ids) async {
    final inputs = await _stewardInputs(s);
    if (inputs == null) throw const NotebookException(stewardRetireRefusedText);
    final found = [
      for (final x in stewardBoxesIn(inputs.files))
        if (x.box.id == box) x,
    ];
    // Found on no page: a page being removed that can't be read may hold it,
    // whatever `retired` says, so that is refused.
    if (found.isEmpty &&
        inputs.files.any((f) => !f.readable && ids.any(f.mayHold))) {
      throw const NotebookException(stewardRetireRefusedText);
    }
    if (!found.any((x) => ids.contains(x.pageId))) return null;
    final pages = {for (final x in found) x.pageId};
    if (inputs.files.any((f) => !f.readable && pages.any(f.mayHold))) {
      throw const NotebookException(stewardRetireRefusedText);
    }
    return _stewardReadableVersions(found);
  }

  // The versions of [found]. One that can't be read may hold a tombstone the
  // retire would lose: refused.
  List<StewardBoxData> _stewardReadableVersions(List<StewardBoxSeen> found) {
    if (found.any((x) => x.versionRefused)) {
      throw const NotebookException(stewardRemoveRefusedText);
    }
    return [
      for (final x in found)
        if (x.typeAllowed) ...stewardBoxVersionsOf(x.box).versions,
    ];
  }

  // [onDisk] with what [versions] of the migrated box [box] restrict, retired
  // unless the box is [gone].
  Binder _stewardRetired(Binder onDisk, String box, List<StewardBoxData> versions, {bool gone = false}) {
    final st = onDisk.steward;
    final f = st?.migratedFrom;
    if (st == null || f == null || f.box != box) return onDisk;
    final r = stewardBoxRestrictions(versions, baselineClosedWrites: f.closedWrites);
    final next = st.restricted(revoked: r.revoked, closedOff: r.closedOff);
    return onDisk.withSteward((gone ? next : next.withMigratedFrom(f.withRetired(true))).json);
  }

  Future<void> _stewardRetireNow(BinderSection s, String box, List<StewardBoxData> versions, {bool gone = false}) =>
      _stewardRetireChange(s, (b) => _stewardRetired(b, box, versions, gone: gone));

  // [_stewardChangeNow]; a refusal says the box can't be checked.
  Future<void> _stewardRetireChange(BinderSection s, Binder Function(Binder onDisk) apply) async {
    try {
      await _stewardChangeNow(s, apply);
    } on NotebookException {
      throw const NotebookException(stewardRetireRefusedText);
    }
  }

  // Before a page of [loc] whose file holds exactly [text] is removed: what the
  // migrated box in it restricts is in the binder file, or this throws. The box
  // may have changed since [_stewardBeforeRemoving]. Never on the save chain.
  Future<void> _stewardBeforeTextGoes(String loc, String text) async {
    final s = _binders[loc];
    final b = s?.saved ?? s?.binder;
    final from = b?.steward?.migratedFrom;
    if (s == null || b == null || from == null || !text.contains(from.box)) return;
    final NotedPage page;
    try {
      page = readPage(text);
    } on Object {
      throw const NotebookException(stewardRetireRefusedText);
    }
    final found = _stewardMigratedIn(loc, page, b);
    if (found.isEmpty) return;
    final versions = _stewardReadableVersions(found);
    // Nothing new, as nearly always: no change queued behind the saves.
    final read = await _stewardPageRead(() => _binderStore(Directory(s.path)).read());
    if (read is BinderFound) {
      final st = read.binder.steward;
      final next = _stewardRetired(read.binder, from.box, versions).steward;
      if (st != null && next != null && st.equals(next)) return;
    }
    await _afterSaves(() => _stewardRetireNow(s, from.box, versions), what: 'binder steward change of ${s.path}');
  }

  // The migrated box of [b] as [page] of [loc] holds it.
  List<StewardBoxSeen> _stewardMigratedIn(String loc, NotedPage page, Binder? b) {
    final metas = [page.meta, ..._metaChain(page.id).skip(1)];
    final allowed = effectiveBoxTypeAllowed(stewardBoxTypeId, metas, binder: b).allowed;
    final file = StewardPageFile.read(_storeOf(loc).pathFor(page.id), page, stewardTypeAllowed: allowed);
    return [
      for (final x in stewardBoxesIn([file]))
        if (x.box.id == b?.steward?.migratedFrom?.box) x,
    ];
  }

  // [_stewardBeforeTextGoes] for page [p] of [loc], moved by a rename. A page
  // that can't be read is refused only if its last known text holds the box, or
  // there is none; one that isn't downloaded is not read, and refused only if
  // that text holds the box.
  Future<void> _stewardBeforeRename(String loc, String p) async {
    final from = (_binders[loc]?.saved ?? _binders[loc]?.binder)?.steward?.migratedFrom;
    if (from == null) return;
    final path = _storeOf(loc).pathFor(p);
    final read = Notebook._isPlaceholder(path) ? StoredNotDownloaded(path) : await _stewardPageRead(() => _read(path));
    if (read is StoredMissing) return; // the rename says so
    String? text;
    try {
      if (read is StoredBytes) text = read.pageText;
    } on FileSystemException {
      // Not text: can't be read.
    }
    if (text != null) return _stewardBeforeTextGoes(loc, text);
    final known = _known[Notebook._key(path)];
    if (known == null ? read is! StoredNotDownloaded : known.contains(from.box)) {
      throw const NotebookException(stewardRetireRefusedText);
    }
  }

  // Before [toSave] is written over [knownText], from a save, a replay or a
  // merge: the page's file holds the migrated box and [toSave] doesn't. On the
  // save chain unless the caller already runs there.
  Future<void> _stewardBeforeSave(
    String loc,
    NotedPage toSave,
    String? knownText,
  ) async {
    final s = _binders[loc];
    final from = (s?.saved ?? s?.binder)?.steward?.migratedFrom;
    if (from == null || toSave.node(from.box) != null || knownText == null || !knownText.contains(from.box)) return;
    final NotedPage known;
    try {
      known = readPage(knownText);
    } on Object {
      return;
    }
    if (known.node(from.box) is! BoxRecord) return;
    // A version that can't be read is left to the file as it is now.
    final seen = [
      for (final x in _stewardMigratedIn(loc, known, s?.saved ?? s?.binder))
        if (x.typeAllowed) ...stewardBoxVersionsOf(x.box).versions,
    ];
    await _stewardBeforeRemoving(loc, [toSave.id], onlyBox: from.box, nowOnChain: _chain.insideJob, seen: seen);
  }

  // [_stewardBeforeSave] for a replay of the page called [label]: a refusal
  // keeps the entry, tried again later.
  Future<void> _stewardBeforeReplay(String loc, NotedPage toSave, String? knownText, String label) async {
    try {
      await _stewardBeforeSave(loc, toSave, knownText);
    } on NotebookException catch (e) {
      if (!_disposed) _backoff.schedule();
      throw _ReplayFailure(
        e.message == stewardRemoveRefusedText
            ? "the changes to $label are kept in recovery because the page's steward box holds a version that can't be read"
            : "the saved page of $label can't be checked just now",
        detail: e.message,
        transient: true,
      );
    }
  }

  // The inbox ---------------------------------------------------------------------

  // Whether box type [typeId] is available on page [p] as saved (its own
  // header, its parents' and the binder's; 0166). A box of a type that isn't
  // is never decoded here (invariant 2).
  bool _stewardTypeAllowedOn(NotedPage p, String typeId) =>
      effectiveBoxTypeAllowed(typeId, [
        p.meta,
        ..._metaChain(p.id).skip(1),
      ], binder: _binderOf(p.id)).allowed;

  // The steward inbox [boxId] on saved page [p], decoded only when its type is
  // available there, of the version this build reads and not conflicted;
  // else null (the record is left as it is).
  StewardInboxRead? _stewardInboxIn(NotedPage p, String boxId) {
    final n = p.node(boxId);
    if (n is! BoxRecord || n.typeId != stewardInboxTypeId) return null;
    if (blocksAiWrite(n) || isEncryptedBox(n) || n.dataVersion != stewardInboxVersion) return null;
    if (!_stewardTypeAllowedOn(p, stewardInboxTypeId)) return null;
    try {
      return (
        record: n,
        raw: n.toRaw().text,
        data: StewardInboxData.decode(n.data?.decode()),
      );
    } on Object {
      return null;
    }
  }

  /// "Create the inbox": an inbox box on the open page when it is in the
  /// binder and allows the type, else on the first top-level page that does.
  Future<void> createStewardInbox(String binderPath) async {
    final s = _stewardWritable(binderPath);
    final view = await _stewardViewNow(binderPath);
    if (view.inboxes.isNotEmpty) {
      throw const NotebookException('This binder has an inbox.');
    }
    final ic = modules.codecs.codecFor(stewardInboxTypeId);
    if (ic == null) {
      throw const NotebookException('No page here allows the steward inbox.');
    }
    bool allows(String id) =>
        !disallowedBoxTypesFor(id).contains(stewardInboxTypeId) &&
        !isReadOnlyPage(id);
    String? target;
    final open = currentId;
    if (open != null && _loc[open] == binderPath && allows(open)) {
      target = open;
    } else {
      for (final m in s.tree.roots) {
        if (allows(m.id)) {
          target = m.id;
          break;
        }
      }
    }
    if (target == null) {
      throw const NotebookException('No page here allows the steward inbox.');
    }
    final page = target;
    if (_current?.page.id == page) await _flushSaves();
    final made = await _updateClosedPage(binderPath, page, (p) {
      var bottom = 0.0;
      for (final b in p.nodes.whereType<BoxRecord>()) {
        if (b.bounds.bottom > bottom) bottom = b.bounds.bottom;
      }
      final at = DateTime.now().millisecondsSinceEpoch;
      return p.insertNode(
        createBox(
          ic,
          Bounds(40, bottom + 24, 360, 120),
          device: deviceName,
          at: at,
        ),
      );
    }, adoptMeta: false, inTime: true);
    if (made == null) {
      throw const NotebookException("The inbox couldn't be made.");
    }
    final c = _current;
    if (c != null && c.page.id == page) {
      final key = Notebook._key(_storeOf(binderPath).pathFor(page));
      _known[key] ??= writePage(made);
      _absorbKnown(key, c);
    }
    _touch(binderPath);
    for (final n in made.nodes) {
      if (n is BoxRecord && n.typeId == stewardInboxTypeId) {
        await _stewardSettingsChange(s, (st) => st.withInbox(page, n.id));
        break;
      }
    }
    await stewardView(binderPath);
  }

  // A write to the binder's one inbox: [change] on its saved data. Throws when
  // there is none or it can't be written, a refused box included.
  Future<StewardInboxData?> _stewardInboxWrite(
    String binderPath,
    StewardInboxData? Function(StewardInboxData d) change,
  ) async {
    _stewardWritable(binderPath);
    final view = await _stewardViewNow(binderPath);
    final inbox = view.inbox;
    if (inbox == null) {
      throw const NotebookException('This binder has no inbox.');
    }
    StewardInboxData? out;
    var read = false;
    final ok = await _stewardPublishBox(binderPath, inbox.page, inbox.box, (live) {
      read = live is StewardInboxData;
      return out = live is StewardInboxData ? change(live) : null;
    });
    if (ok == null || !read) {
      throw const NotebookException("The inbox couldn't be changed.");
    }
    await stewardView(binderPath, settle: false);
    return out;
  }

  /// Route: entry [entryId] routed to page [page] (and box [box]); it stays
  /// open.
  Future<void> routeStewardEntry(
    String binderPath,
    String entryId,
    String page, {
    String? box,
  }) => _stewardInboxWrite(
    binderPath,
    (d) => d.findEntry(entryId) == null
        ? null
        : d.withRoute(entryId, page, box: box),
  );

  /// Defer: entry [entryId] hidden from the badge until [until].
  Future<void> deferStewardEntry(
    String binderPath,
    String entryId,
    DateTime until,
  ) => _stewardInboxWrite(
    binderPath,
    (d) => d.findEntry(entryId) == null ? null : d.withDefer(entryId, until),
  );

  /// Mark handled: entry [entryId] dismissed with the outcome `handled`.
  Future<void> markStewardEntryHandled(String binderPath, String entryId) =>
      _stewardInboxWrite(
        binderPath,
        (d) => d.findEntry(entryId) == null ? null : d.markHandled(entryId),
      );

  /// The note boxes File may target in binder [binderPath]: plain note boxes,
  /// not encrypted, conflicted or read-only, on pages that aren't locked, and
  /// whose content reads as a note, as (page, box, first line). With [route] (which
  /// writes nothing into the box) one that doesn't read is a target too.
  Future<List<({String page, String box, String name})>> stewardFileTargets(
    String binderPath, {
    bool route = false,
  }) async {
    final s = _stewardSection(binderPath);
    if (s == null) return const [];
    final out = <({String page, String box, String name})>[];
    for (final id
        in _loc.entries
            .where((e) => e.value == binderPath)
            .map((e) => e.key)
            .toList()) {
      if (isReadOnlyPage(id)) continue;
      final c = _current;
      final NotedPage page;
      if (c != null && c.page.id == id) {
        page = c.page;
      } else {
        try {
          page = await _stewardPageRead(() => _loadPage(_storeOf(binderPath), id));
        } on Object {
          continue;
        }
      }
      // Asked of the page itself, as File does: no note is decoded where notes are off (0166).
      if (!_stewardTypeAllowedOn(page, 'noted.note')) continue;
      for (final n in page.nodes) {
        if (n is! BoxRecord ||
            n.typeId != 'noted.note' ||
            blocksAiWrite(n) ||
            isEncryptedBox(n) ||
            n.dataVersion != 1 ||
            (!route && !_noteTakesBlocks(n))) {
          continue;
        }
        final first =
            n.snapshotText
                .split(RegExp(r'\r?\n'))
                .where((l) => l.trim().isNotEmpty)
                .firstOrNull ??
            '';
        out.add((
          page: id,
          box: n.id,
          name:
              '${Notebook._titleOrUntitled(page.meta.title)}: ${first.isEmpty ? 'Note' : first}',
        ));
      }
    }
    return out;
  }

  // Whether blocks can be appended to note box [n]: it decodes, and its document
  // has the shape a note has (0303). Only for a box whose type is allowed there, at
  // the version this build reads.
  bool _noteTakesBlocks(BoxRecord n) {
    final r = modules.codecs.resolve(n);
    if (r is! LiveBox) return false;
    final json = r.codec.encode(r.data);
    return json is Map && unrecognizedDocumentShape(json.cast<String, Object?>()) == null;
  }

  // Whether a block marked with entry [entryId] is anywhere in [json], whatever
  // its shape ([noteDocumentHasEntry] looks only where a note has blocks).
  static bool _holdsEntryMark(Object? json, String entryId) => switch (json) {
    final Map<Object?, Object?> m => m[stewardEntryAttribute] == entryId || m.values.any((v) => _holdsEntryMark(v, entryId)),
    final List<Object?> l => l.any((v) => _holdsEntryMark(v, entryId)),
    _ => false,
  };

  /// Test seam: runs after File step (i) or (ii) lands; a throw stops File
  /// there (a crash).
  static Future<void> Function(String step)? fileStepHookForTest;

  /// Test seam: told each note box whose data File decodes.
  static void Function(BoxRecord box)? fileReadsNoteForTest;

  /// File entry [entryId] into note box [box] on page [page] (B6 of 0249's
  /// write, N6): (i) `filing` is set; (ii) every page of the binder is
  /// searched for a block marked with the entry: found, the append is
  /// skipped, else the entry's blocks are appended (the first marked); (iii)
  /// the entry is `filed`. An entry with `filing` finishes into its target;
  /// a filed one refuses.
  Future<void> fileStewardEntry(
    String binderPath,
    String entryId, {
    String? page,
    String? box,
  }) => holdingFolderNames(() async {
    final view = await _stewardViewNow(binderPath);
    final entry = view.inbox?.data.findEntry(entryId);
    if (entry == null) {
      throw const NotebookException('That entry is not there any more.');
    }
    if (entry.status == 'filed') {
      final f = entry.filed;
      throw NotebookException(
        'Already filed in ${f == null ? 'another page' : Notebook._titleOrUntitled(_metas[f.page]?.title ?? '')}.',
      );
    }
    var target = entry.filing;
    if (target == null) {
      if (page == null || box == null) {
        throw const NotebookException('Pick a note box to file into.');
      }
      final valid = (await stewardFileTargets(binderPath))
          .any((t) => t.page == page && t.box == box);
      if (!valid) {
        throw const NotebookException("That box can't take the entry.");
      }
      // (i) A target recorded meanwhile stands.
      var open = false;
      ({String page, String box})? recorded;
      await _stewardInboxWrite(binderPath, (d) {
        final e = d.findEntry(entryId);
        open = e != null && e.status != 'filed';
        recorded = e?.filing;
        return open && recorded == null ? d.withFiling(entryId, page, box) : null;
      });
      if (!open) throw const NotebookException('The entry changed meanwhile; try again.');
      target = recorded ?? (page: page, box: box);
      await fileStepHookForTest?.call('i');
    }
    // (ii) A page that can't be read: wait and retry, never append.
    final s = _stewardSection(binderPath)!;
    final inputs = await _stewardInputs(s);
    if (inputs == null) {
      throw const NotebookException("The binder can't be read now; try again.");
    }
    if (inputs.files.any((f) => !f.readable)) {
      throw const NotebookException(
        "A page of this binder can't be read now; try again.",
      );
    }
    // The target is judged only in the file the append writes to: another file
    // with its page id (a conflict copy, a copied folder) says nothing of it. The
    // marker is looked for in every file.
    final targetFile = Notebook._key(_storeOf(binderPath).pathFor(target.page));
    var marked = false;
    var targetThere = false;
    var targetUnreadable = false;
    var targetHeld = false; // there, but this build may not decode it now
    var targetEncrypted = false;
    var damagedHolds = false; // a note that doesn't read as one holds the marker
    for (final f in inputs.files) {
      // Note boxes are decoded only where the type is available, at the version
      // this build reads (invariant 2, 0166).
      final allowed = _stewardTypeAllowedOn(f.page!, 'noted.note');
      for (final n in f.page!.nodes) {
        if (n is! BoxRecord) continue;
        final isTarget = f.page!.id == target.page && n.id == target.box && Notebook._key(f.path) == targetFile;
        if (isEncryptedBox(n)) {
          if (isTarget) targetEncrypted = true;
          continue;
        }
        if (n.typeId != 'noted.note') continue;
        if (!allowed || n.dataVersion != 1) {
          if (isTarget) targetHeld = true;
          continue;
        }
        fileReadsNoteForTest?.call(n);
        if (isTarget) {
          targetThere = true;
          targetUnreadable = !_noteTakesBlocks(n);
        }
        try {
          final d = n.data?.decode();
          if (d is Map && noteDocumentHasEntry(d['document'], entryId)) {
            marked = true;
          } else if (_holdsEntryMark(d, entryId)) {
            damagedHolds = true;
          }
        } on Object {
          // Not a note it can read.
        }
      }
    }
    if (!marked) {
      // It may hold the entry already, and can read again: the marker stays.
      if (targetHeld) {
        throw const NotebookException(
          "The note box it was being filed into can't be read now. Try again later.",
        );
      }
      // The marker goes: the user picks again.
      Future<Never> pickAnother(String why) async {
        await _stewardInboxWrite(
          binderPath,
          (d) => d.findEntry(entryId)?.filing == null
              ? null
              : d.withoutFiling(entryId),
        );
        throw NotebookException('$why Pick another.');
      }

      if (!targetThere) {
        // An encrypted note never reads here, so keeping the marker would hold
        // the entry for good: it may be filed twice, but is never lost.
        await pickAnother(
          targetEncrypted
              ? 'The note box it was being filed into is encrypted.'
              : 'The box it was being filed into is gone.',
        );
      }
      // It may be filed already, in a note that can't be read: appended again it
      // would be there twice. The marker stays until that note reads.
      if (damagedHolds) {
        throw const NotebookException("The note box couldn't be changed.");
      }
      // The refusal is certain and the entry is in no note.
      const refused = "The note box couldn't be changed.";
      if (targetUnreadable) await pickAnother(refused);
      final blocks = stewardEntryBlocks(entry);
      // Set only when the closure refused the box's shape: nothing was
      // published, so the marker can go (any other failure may have landed).
      var shapeRefused = false;
      final ok = await _stewardPublishBox(binderPath, target.page, target.box, (
        live,
      ) {
        shapeRefused = false;
        final codec = modules.codecs.codecFor('noted.note');
        if (codec == null) return null;
        final json = codec.encode(live);
        if (json is! Map) return null;
        // Content of a shape it doesn't recognize is never replaced: refused.
        if (unrecognizedDocumentShape(json.cast<String, Object?>()) != null) {
          shapeRefused = !_holdsEntryMark(json, entryId);
          return null;
        }
        final doc = json['document'] is Map
            ? Map<String, Object?>.from(json['document']! as Map)
            : <String, Object?>{'type': 'page'};
        if (noteDocumentHasEntry(doc, entryId)) return null;
        final kids = [
          if (doc['children'] is List) ...(doc['children']! as List),
        ];
        doc['children'] = [...kids, ...blocks];
        return codec.decode({
          ...json.cast<String, Object?>(),
          'document': doc,
        }, 1);
      });
      if (ok != true) {
        if (shapeRefused) await pickAnother(refused);
        throw const NotebookException("The note box couldn't be changed.");
      }
      await fileStepHookForTest?.call('ii');
    }
    // (iii)
    final t = target;
    await _stewardInboxWrite(
      binderPath,
      (d) => d.findEntry(entryId)?.status == 'filed'
          ? null
          : d.finishFiled(entryId, t.page, t.box),
    );
  });

  /// "Keep this one" with two inboxes: the other's entries, as one saved
  /// snapshot of it, are carried in by the inbox merge; the other box is then
  /// removed only while its file still holds exactly that snapshot
  /// (delete-if-unchanged), and only while the kept box's saved file, checked
  /// right before the delete publishes, holds every entry of it. Anything that
  /// changed meanwhile keeps both.
  Future<void> keepStewardInbox(
    String binderPath,
    String page,
    String box,
  ) async {
    final view = await _stewardViewNow(binderPath);
    if (view.inboxes.length < 2) return;
    final s = _stewardSection(binderPath)!;
    final inputs = await _stewardInputs(s);
    if (inputs == null) {
      throw const NotebookException("The binder can't be read now; try again.");
    }
    final destPath = _storeOf(binderPath).pathFor(page);
    // The kept box in [p] holds all of [source]: merging it in changes
    // nothing, so no entry, and no newer text or status, is only in [source].
    bool holdsIn(NotedPage p, StewardInboxData source) {
      final kept = _stewardInboxIn(p, box);
      if (kept == null) return false;
      final merged = mergeStewardInbox(StewardInboxData.empty(), kept.data, source);
      return stewardJsonEquals(merged.json, kept.data.json);
    }

    // The kept box's saved file holds all of [source].
    bool destHolds(StewardInboxData source) {
      try {
        final r = _readSync(destPath);
        if (r is! StoredBytes) return false;
        return holdsIn(readPage(r.pageText), source);
      } on Object {
        return false;
      }
    }

    for (final (op, ob) in view.inboxes) {
      if (op == page && ob == box) continue;
      // The exact snapshot merged is the one the delete is checked against.
      StewardInboxRead? snap;
      for (final f in inputs.files) {
        final p = f.page;
        if (p == null || p.id != op) continue;
        if (p.node(ob) == null) continue;
        snap = _stewardInboxIn(p, ob);
        if (snap == null) break;
      }
      if (snap == null) {
        throw const NotebookException(
          "The other inbox can't be read, so it was kept.",
        );
      }
      final source = snap.data;
      final raw = snap.raw;
      await _stewardPublishBox(binderPath, page, box, (live) {
        if (live is! StewardInboxData) return null;
        final merged = mergeStewardInbox(StewardInboxData.empty(), live, source);
        return stewardJsonEquals(merged.json, live.json) ? null : merged;
      });
      if (!destHolds(source)) {
        throw const NotebookException(
          "The entries couldn't be carried over, so both inboxes were kept.",
        );
      }
      if (_current?.page.id == op) await _flushSaves();
      var changed = false;
      var notHeld = false;
      final samePage = op == page;
      try {
        final removed = await _updateClosedPage(
          binderPath,
          op,
          (p) {
            final n = p.node(ob);
            if (n is! BoxRecord || n.toRaw().text != raw) {
              changed = true;
              return null; // changed since the merge: kept
            }
            // Both on this page: the page published is the one checked.
            if (samePage && !holdsIn(p, source)) {
              notHeld = true;
              return null;
            }
            return p.removeNode(ob);
          },
          adoptMeta: false,
          // Right before the delete publishes: the kept box still holds them.
          authorize: samePage
              ? null
              : () => destHolds(source) ? null : AiLinkCode.busy,
          inTime: true,
        );
        if (removed == null && notHeld) {
          throw const NotebookException(
            "The entries couldn't be carried over, so both inboxes were kept.",
          );
        }
        if (removed == null && changed) {
          throw const NotebookException(
            'The other inbox changed, so both inboxes were kept. Try again.',
          );
        }
      } on _StewardDenied {
        throw const NotebookException(
          "The entries couldn't be carried over, so both inboxes were kept.",
        );
      }
      final c = _current;
      if (c != null && c.page.id == op) {
        final key = Notebook._key(_storeOf(binderPath).pathFor(op));
        _absorbKnown(key, c);
      }
    }
    await _stewardSettingsChange(s, (st) => st.withInbox(page, box));
    await stewardView(binderPath);
  }

  // Ownership (task 4b) ------------------------------------------------------------

  // The steward of binder [view] as ownership sees it: settings in the binder
  // file with every restriction applied, or null (none, blocked, off).
  StewardRef? _stewardOwnerRef(StewardView? view) {
    final e = view?.inBinder;
    if (e == null || e.deletedByOlder) return null;
    return stewardRefOf(e.data, stewardId: e.id, binderId: view!.binderId);
  }

  // Why reassign (or its list) can't run now, or null.
  String? _stewardReassignRefusal(StewardView? view) {
    final e = view?.effective;
    if (view == null) return "The binder file can't be read now.";
    if (e is StewardBlocked) return e.reason;
    if (e is StewardSwitchedOff) {
      return 'Steward boxes are not allowed in this binder.';
    }
    if (e is! StewardInBinder) {
      return 'Set up the steward in Binder settings first.';
    }
    if (e.deletedByOlder) {
      return 'The steward box was deleted by an older version of Noted. Reconnect first.';
    }
    final ref = _stewardOwnerRef(view);
    if (ref == null || ref.live.isEmpty) return stewardReassignNeedsCodeText;
    return null;
  }

  // Every page of the binder as the notebook holds it (the open page as it is
  // on screen, a closed page as its file says) and what the boxes' owners say
  // about [ref].
  Future<({List<StewardOrphan> orphans, int owned, int unchecked})>
  _stewardScan(String binderPath, StewardRef ref) async {
    final orphans = <StewardOrphan>[];
    var owned = 0;
    var unchecked = await _stewardUnreadablePages(binderPath).then((l) => l.length);
    for (final id
        in _loc.entries
            .where((e) => e.value == binderPath)
            .map((e) => e.key)
            .toList()) {
      if (_isLocked(binderPath)) {
        unchecked++;
        continue;
      }
      final c = _current;
      final NotedPage page;
      if (c != null && c.page.id == id) {
        page = c.page;
      } else {
        try {
          page = await _stewardPageRead(() => _loadPage(_storeOf(binderPath), id));
        } on Object {
          unchecked++;
          continue;
        }
      }
      // Pages that hold boxes left unread count once, with the unreadable pages.
      var holdsUnchecked = false;
      for (final n in page.nodes) {
        if (n is! BoxRecord) continue;
        switch (stewardOwnershipOf(n, ref, available: _stewardAvailable(id, page.meta))) {
          case StewardOwnership.none:
            break;
          case StewardOwnership.unchecked:
            holdsUnchecked = true;
          case StewardOwnership.resolves:
            owned++;
          case StewardOwnership.orphan || StewardOwnership.orphanUnreadable:
            final first =
                n.snapshotText
                    .split(RegExp(r'\r?\n'))
                    .where((l) => l.trim().isNotEmpty)
                    .firstOrNull ??
                '';
            orphans.add(
              StewardOrphan(
                page: id,
                pageTitle: pageTitleOf(id) ?? '',
                box: n.id,
                typeId: n.typeId,
                name: first.length > 60 ? '${first.substring(0, 60)}…' : first,
                skip: _stewardOrphanSkip(
                  n,
                  stewardOwnershipOf(n, ref),
                  id,
                ),
              ),
            );
        }
      }
      if (holdsUnchecked) unchecked++;
    }
    return (orphans: orphans, owned: owned, unchecked: unchecked);
  }

  // The page files of the binder's folders that can't be read now, by the page
  // id their name shows (empty: unknown).
  Future<List<String>> _stewardUnreadablePages(String binderPath) async {
    final s = _stewardSection(binderPath);
    if (s == null) return const [];
    final inputs = await _stewardInputs(s);
    if (inputs == null) return const ['']; // none of them can be read
    return [
      for (final f in inputs.files)
        if (!f.readable) f.mayBe.firstOrNull ?? '',
    ];
  }

  // Whether a box's type is available on page [pageId] (meta [meta]): its module
  // on at a data version it reads, and the page and binder allowing it. Checked
  // before a box's payload is decoded (invariant 2, 0111, 0166).
  bool Function(BoxRecord) _stewardAvailable(String pageId, PageMeta meta) =>
      (b) => _stewardUnavailableWhy(b, pageId, meta) == null;

  // Why [b]'s type isn't available on page [pageId] (meta [meta]), or null.
  String? _stewardUnavailableWhy(BoxRecord b, String pageId, PageMeta meta) {
    final codec = modules.codecs.codecFor(b.typeId);
    if (codec == null) return 'this box type is switched off';
    if (b.dataVersion > codec.dataVersion) return 'set up by a newer version of Noted';
    final chain = [meta, ..._metaChain(pageId).skip(1)];
    return effectiveBoxTypeAllowed(b.typeId, chain, binder: _binderOf(pageId)).allowed ? null : 'this box type is switched off here';
  }

  String? _stewardOrphanSkip(BoxRecord b, StewardOwnership o, String pageId) {
    if (o == StewardOwnership.orphanUnreadable) {
      return 'set up by a newer version of Noted';
    }
    if (b.isConflicted) return 'settle the conflict first';
    if (blocksAiWrite(b)) return 'it has another version that can\'t be read here';
    if (b.isSealed) return sealedBoxText;
    if (_issuingNow(pageId, b.id)) return stewardReassignBusyText;
    return null;
  }

  /// The boxes a steward owned that the binder's steward no longer resolves
  /// to, per page, with why one would be skipped; and why reassign can't run
  /// now ([refusal]), if so.
  Future<({List<StewardOrphan> orphans, int unchecked, String? refusal})>
  stewardOrphans(String binderPath) async {
    final view = await stewardView(binderPath, settle: false);
    final ref = _stewardOwnerRef(view);
    if (ref == null) {
      return (
        orphans: const <StewardOrphan>[],
        unchecked: 0,
        refusal: _stewardReassignRefusal(view),
      );
    }
    final scan = await _stewardScan(binderPath, ref);
    return (
      orphans: scan.orphans,
      unchecked: scan.unchecked,
      refusal: _stewardReassignRefusal(view),
    );
  }

  // The binder's steward as the menus see it, from the binder file the
  // notebook holds (no restrictions of copies): null when none or no live code.
  StewardRef? _stewardMenuRef(String binderPath) {
    final sec = _binders[binderPath];
    final b = sec?.saved ?? sec?.binder;
    final st = b?.steward;
    if (b == null || st == null || !st.hasLiveCode(b.id)) return null;
    return st.ref(b.id);
  }

  /// Whether assigning orphaned boxes to binder [binderPath]'s steward is on
  /// offer now: its settings are in the binder file and it holds a live code.
  bool stewardCanAssign(String binderPath) =>
      _stewardMenuRef(binderPath) != null && !_isLocked(binderPath);

  /// Whether box [boxId] on the open page is an orphan the binder's steward
  /// could take (its owner no steward resolves to, and not conflicted, busy or
  /// of a newer version): what the box menu's "Assign to the steward" needs.
  bool stewardBoxIsOrphan(String boxId) {
    final c = _current;
    if (c == null || c.readOnly) return false;
    final path = binderOfPage(c.page.id);
    final ref = path == null ? null : _stewardMenuRef(path);
    final n = c.page.node(boxId);
    if (ref == null || n is! BoxRecord) return false;
    final o = stewardOwnershipOf(n, ref, available: _stewardAvailable(c.page.id, c.page.meta));
    return o == StewardOwnership.orphan &&
        _stewardOrphanSkip(n, o, c.page.id) == null &&
        effectiveBoxTypeAllowed(n.typeId, [
          c.page.meta,
          ..._metaChain(c.page.id).skip(1),
        ], binder: _binderOf(c.page.id)).allowed;
  }

  /// A signal that changes when a page file of binder [binderPath] changes
  /// (a sync, another program): the file stamps the notebook last classified.
  String stewardPagesStamp(String binderPath) {
    final store = _storeOf(binderPath);
    final out = StringBuffer();
    for (final e in _loc.entries) {
      if (e.value != binderPath) continue;
      out
        ..write(e.key)
        ..write('=')
        ..write(_fileStamps[Notebook._key(store.pathFor(e.key))])
        ..write(';');
    }
    return out.toString();
  }

  /// "Assign to the steward" on box [boxId] of the open page. Throws a
  /// [NotebookException] saying why when it could not be assigned.
  Future<void> assignStewardOrphan(String boxId) => holdingFolderNames(() async {
    final c = _current;
    final path = c == null ? null : binderOfPage(c.page.id);
    if (c == null || path == null) {
      throw const NotebookException("This box isn't in a binder.");
    }
    final r = await reassignStewardOrphans(path, page: c.page.id, box: boxId);
    if (r.assigned == 0) {
      throw NotebookException(
        r.skipped.isEmpty
            ? 'The steward already holds this box.'
            : "Couldn't assign it: ${r.skipped.first.reason}.",
      );
    }
  });

  /// Assigns every orphaned box of page [pageId] (null: of binder
  /// [binderPath]) to the steward; the text to show for what it did.
  Future<String> assignStewardOrphansIn(
    String binderPath, {
    String? pageId,
  }) => holdingFolderNames(() async {
    final r = await reassignStewardOrphans(binderPath, page: pageId);
    if (r.assigned == 0 && r.skipped.isEmpty) {
      return 'No box was waiting for the steward.';
    }
    final left = r.skipped.length;
    return left == 0
        ? 'Assigned ${r.assigned} to the steward.'
        : 'Assigned ${r.assigned} to the steward. $left skipped: ${r.skipped.map((k) => k.reason).toSet().join('; ')}.';
  });

  /// The warning before revoking [codeId] of binder [binderPath]: how many
  /// note, flow and AI boxes resolve to the steward ([atLeast] when a page
  /// couldn't be checked). Null when no warning is due: the code is not the
  /// steward's last live one (revoking one of several orphans nothing), or
  /// the steward owns nothing. Throws when the binder can't be read now.
  Future<({int count, bool atLeast})?> stewardRevokeWarning(
    String binderPath,
    String codeId,
  ) async {
    final view = await _stewardViewNow(binderPath);
    final ref = _stewardOwnerRef(view);
    if (ref == null || ref.live.length != 1 || !ref.live.contains(codeId)) {
      return null;
    }
    final scan = await _stewardScan(binderPath, ref);
    final atLeast = scan.unchecked > 0;
    if (scan.owned == 0 && !atLeast) return null;
    return (count: scan.owned, atLeast: atLeast);
  }

  /// Assigns the orphans to the binder's steward (task 4b), for one box
  /// ([page] and [box]), a page ([page]) or the binder: per page file one
  /// publish-first compare-and-swap that sets the owner to the steward with
  /// its live code of the lowest id and writes Organize explicitly. It is not
  /// an undo step and deletes nothing. Boxes it can't assign are skipped with
  /// the reason; a rerun picks them up. Throws when the steward can't be used
  /// now (blocked, off, no live code).
  Future<StewardReassignResult> reassignStewardOrphans(
    String binderPath, {
    String? page,
    String? box,
  }) async {
    _stewardWritable(binderPath);
    final view = await stewardView(binderPath, settle: false);
    final why = _stewardReassignRefusal(view);
    if (why != null) throw NotebookException(why);
    final ref = _stewardOwnerRef(view)!;
    final code = (ref.live.toList()..sort()).first;
    final binderId = view!.binderId;
    final skipped = <StewardSkip>[];
    var assigned = 0;
    final ids = [
      for (final e in _loc.entries)
        if (e.value == binderPath && (page == null || e.key == page)) e.key,
    ];
    for (final id in ids) {
      if (_isLocked(binderPath)) {
        skipped.add(StewardSkip(id, '', "couldn't be checked"));
        continue;
      }
      assigned += await _stewardReassignPage(
        binderPath,
        id,
        ref,
        code,
        binderId,
        box,
        skipped,
      );
    }
    if (page == null) {
      for (final id in await _stewardUnreadablePages(binderPath)) {
        if (!ids.contains(id)) {
          skipped.add(StewardSkip(id, '', "couldn't be checked"));
        }
      }
    } else if (ids.isEmpty) {
      skipped.add(StewardSkip(page, box ?? '', "couldn't be checked"));
    }
    notifyListeners();
    return (assigned: assigned, skipped: skipped);
  }

  // One page of the reassign: one compare-and-swap of its file. The number of
  // boxes assigned.
  Future<int> _stewardReassignPage(
    String loc,
    String pageId,
    StewardRef ref,
    String code,
    String binderId,
    String? onlyBox,
    List<StewardSkip> skipped,
  ) async {
    if (_current?.page.id == pageId) await _flushSaves();
    final done = <String>[];
    final skips = <StewardSkip>[];
    final lowered = {..._levelsLowered};
    try {
      final published = await _stewardPublishPage(loc, pageId, (p) {
        done.clear();
        skips.clear();
        var next = p;
        for (final b in p.nodes.whereType<BoxRecord>()) {
          if (onlyBox != null && b.id != onlyBox) continue;
          final o = stewardOwnershipOf(b, ref, available: _stewardAvailable(pageId, p.meta));
          if (o == StewardOwnership.unchecked) {
            final why = _stewardUnavailableWhy(b, pageId, p.meta);
            if (onlyBox != null && why != null) skips.add(StewardSkip(pageId, b.id, why));
            continue;
          }
          if (o == StewardOwnership.none || o == StewardOwnership.resolves) {
            continue;
          }
          final skip = _stewardOrphanSkip(b, o, pageId);
          if (skip != null) {
            skips.add(StewardSkip(pageId, b.id, skip));
            continue;
          }
          if (!effectiveBoxTypeAllowed(b.typeId, [
            p.meta,
            ..._metaChain(p.id).skip(1),
          ], binder: _binderOf(p.id)).allowed) {
            skips.add(
              StewardSkip(pageId, b.id, 'this box type is switched off here'),
            );
            continue;
          }
          final r = modules.codecs.resolve(b);
          if (r is! LiveBox || !r.codec.hasBoxSettings) {
            skips.add(StewardSkip(pageId, b.id, "couldn't be read"));
            continue;
          }
          final settings = boxSettingsReassigned(
            r.codec.boxSettings(r.data),
            ref,
            code,
          );
          next = next.replaceNode(
            commitBox(
              b,
              r.codec,
              r.codec.withBoxSettings(r.data, settings),
              device: deviceName,
              at: now().millisecondsSinceEpoch,
              keepStored: true,
            ),
          );
          done.add(b.id);
        }
        return done.isEmpty ? null : next;
      });
      skipped.addAll(skips);
      if (published == null) return 0;
    } on FormatException {
      skipped.add(StewardSkip(pageId, onlyBox ?? '', "couldn't be checked"));
      return 0;
    } on PageFormatException {
      skipped.add(StewardSkip(pageId, onlyBox ?? '', "couldn't be checked"));
      return 0;
    } on Object catch (e) {
      final reason = e is NotebookException ? e.message : '$e';
      for (final b in done.isEmpty ? [onlyBox ?? ''] : done) {
        skipped.add(StewardSkip(pageId, b, "couldn't be written: $reason"));
      }
      skipped.addAll(skips);
      return 0;
    }
    // This machine confirms what the user just assigned (0244).
    for (final b in done) {
      if (_levelLowered(pageId, b) != (lowered['$pageId/$b'] ?? 0)) continue;
      try {
        aiAccess?.store.confirmStewardLevelFor(
          binder: binderId,
          steward: ref.id,
          page: pageId,
          box: b,
          level: StewardLevel.organize,
        );
      } on Object {
        // Asked on the next write instead.
      }
    }
    return done.length;
  }

  // Default level (B2) ------------------------------------------------------------

  /// "Apply to existing boxes": the default level written into each note and
  /// flow box of the binder that stores no level for a live code (never AI,
  /// drawing, image or file boxes); confirmed on this machine. Returns how
  /// many boxes changed.
  Future<int> applyStewardDefaultLevel(String binderPath) => holdingFolderNames(() async {
    final s = _stewardWritable(binderPath);
    final st = s.saved?.steward;
    if (st == null) return 0;
    final level = st.defaultLevel;
    final ref = st.ref(s.binder!.id);
    if (ref.live.isEmpty || level == StewardLevel.read) return 0;
    var changed = 0;
    for (final id
        in _loc.entries
            .where((e) => e.value == binderPath)
            .map((e) => e.key)
            .toList()) {
      if (isReadOnlyPage(id)) continue;
      final c = _current;
      final NotedPage page;
      if (c != null && c.page.id == id) {
        page = c.page;
      } else {
        try {
          page = await _stewardPageRead(() => _loadPage(_storeOf(binderPath), id));
        } on Object {
          continue;
        }
      }
      final off = disallowedBoxTypesFor(id);
      for (final n in page.nodes) {
        if (n is! BoxRecord ||
            !isStewardWritable(n.typeId, n.dataVersion) ||
            off.contains(n.typeId) ||
            blocksAiWrite(n) ||
            isEncryptedBox(n)) {
          continue;
        }
        final lowered = _levelLowered(id, n.id);
        final ok = await _stewardPublishBox(binderPath, id, n.id, (live) {
          final codec = modules.codecs.codecFor(n.typeId);
          if (codec == null || !codec.hasBoxSettings) return null;
          final next = boxSettingsWithDefaultLevelFor(
            codec.boxSettings(live),
            ref,
            level,
          );
          return next == null ? null : codec.withBoxSettings(live, next);
        });
        if (ok != true) continue;
        changed++;
        if (_levelLowered(id, n.id) != lowered) continue;
        try {
          aiAccess?.store.confirmStewardLevelFor(
            binder: s.binder!.id,
            steward: st.id,
            page: id,
            box: n.id,
            level: level,
          );
        } on Object {
          // Asked on the next write instead.
        }
      }
    }
    return changed;
  });

  // The link (N7, B6) ---------------------------------------------------------------

  // The Organize code [codeId] in the binder file's steward settings of any
  // listed binder, through the effective steward with the pending revocations;
  // null when no binder with settings lists it.
  // [persisted]: only the saved settings count, not a revoke or a switch-off
  // that is pending (it may still fail to save).
  Future<StewardHit?> _stewardFindInFile(String codeId, {bool persisted = false}) async {
    final done = <String>{};
    for (final s in _binders.values.toList()) {
      final b = s.saved ?? s.binder;
      if (b == null ||
          !b.hasStewardMember ||
          !done.add(b.id) ||
          !s.available ||
          _isLocked(s.path)) {
        continue;
      }
      final stored = b.steward?.data.code(codeId);
      if (stored == null) continue;
      if (persisted && !await _sweepMayRead(s.path)) throw const AiLookupBusy();
      final inputs = await _stewardInputs(s);
      if (inputs == null) {
        // Silent since it was asked.
        if (persisted && !await _sweepMayRead(s.path)) throw const AiLookupBusy();
        return StewardHit(
          binderId: b.id,
          binderTitle: s.title,
          stewardId: b.steward!.id,
          data: b.steward!.data,
          code: stored,
          blocked: binderUnreadableNowMessage,
        );
      }
      final e = effectiveSteward(
        binder: inputs.binder,
        copies: inputs.copies,
        files: inputs.files,
      );
      switch (e) {
        case StewardInBinder():
          final code = e.code(codeId, b.id);
          if (code == null) return null;
          var data = persisted ? e.data : e.data.withRevoked(stewardRevoking(b.id));
          if (!persisted && _stewardClosingOff.contains(b.id)) {
            data = data.withClosedWrites(false);
          }
          return StewardHit(
            binderId: b.id,
            binderTitle: s.title,
            stewardId: e.id,
            data: data,
            code: code,
            binderPath: s.path,
            migratedPage: e.box.firstOrNull?.pageId,
            migratedBox: e.box.firstOrNull?.box.id,
          );
        case StewardBlocked(:final reason):
          return StewardHit(
            binderId: b.id,
            binderTitle: s.title,
            stewardId: b.steward!.id,
            data: b.steward!.data,
            code: stored,
            blocked: reason,
          );
        case StewardSwitchedOff():
          return StewardHit(
            binderId: b.id,
            binderTitle: s.title,
            stewardId: b.steward!.id,
            data: b.steward!.data,
            code: stored,
            blocked: 'The steward is switched off in this binder.',
          );
        case StewardInBox():
          return null;
      }
    }
    return null;
  }

  // Right before a change: the code in the saved settings, not revoked there or
  // pending, the binder still holding the settings.
  AiLinkCode? _stewardStillHolds(StewardHit hit) {
    final s = hit.binderPath == null ? null : _binders[hit.binderPath];
    final st = (s?.saved ?? s?.binder)?.steward;
    if (s == null || st == null || st.id != hit.stewardId) {
      return AiLinkCode.badCode;
    }
    final c = st.data.code(hit.code.id);
    if (c == null ||
        st.data.revoked.contains(hit.code.id) ||
        stewardRevoking(hit.binderId).contains(hit.code.id)) {
      return AiLinkCode.badCode;
    }
    if (_isLocked(s.path)) return AiLinkCode.locked;
    return null;
  }

  // Validity of a steward in the binder file: the binder not locked, the types
  // allowed at the binder, no two boxes bound to its id, no two inboxes.
  Future<AiLinkCode?> _stewardInFileValidity(StewardHit hit) async {
    final s = hit.binderPath == null ? null : _binders[hit.binderPath];
    if (s == null || _isLocked(s.path)) return AiLinkCode.locked;
    final b = _aiBinderFor(s);
    for (final t in [stewardBoxTypeId, stewardInboxTypeId]) {
      if (!effectiveBoxTypeAllowed(t, const [], binder: b).allowed) {
        return AiLinkCode.notWritable;
      }
    }
    final boxes = await _binderBoxesOf(hit.binderId, stewardBoxTypeId);
    if (boxes.where((x) => x.$2 == hit.stewardId).length > 1) {
      return AiLinkCode.notWritable;
    }
    if ((await _binderBoxesOf(hit.binderId, stewardInboxTypeId)).length > 1) {
      return AiLinkCode.notWritable;
    }
    return null;
  }

  // Delete requests (moved here with the inbox) -------------------------------------

  /// Delete… on a delete request in binder [binderPath]'s inbox: the page
  /// through the page list's flow (its own confirmation); a box after its page
  /// is opened and [confirmBox] said yes to the box it names ("the box
  /// \"Plan\""), as one undo step. The entry is marked handled once the
  /// target is gone; a No keeps both.
  Future<void> deleteRequestedFromSettings(
    String binderPath,
    String entryId, {
    required Future<bool> Function(String what) confirmBox,
  }) async {
    final view = await _stewardViewNow(binderPath);
    final inbox = view.inbox;
    final e =inbox?.data.findEntry(entryId);
    if (inbox == null ||
        e == null ||
        e.type != 'delete_request' ||
        e.byCode == null) {
      throw const NotebookException('That entry is not a delete request.');
    }
    final source = '${e.json['source'] ?? ''}';
    final page = RegExp(r'page:([0-9a-zA-Z]+)').firstMatch(source)?.group(1);
    final box = RegExp(r'box:([0-9a-zA-Z]+)').firstMatch(source)?.group(1);
    if (page == null || !_stewardReaches(page, view.binderId)) {
      throw const NotebookException(
        'The request names a page this steward does not reach, so nothing was deleted.',
      );
    }
    if (box == null) {
      final ui = uiDeletePage;
      if (ui == null) {
        throw const NotebookException('Show the page list to delete a page.');
      }
      await ui(page);
      if (_loc[page] != null) return;
    } else {
      if (currentId != page) await open(page);
      final c = _current;
      if (c == null || c.page.id != page || !c.canDelete(box)) {
        final why = c?.page.id == page ? _whyBoxStays(c?.page.node(box)) : null;
        throw NotebookException(why ?? 'That box is not there any more.');
      }
      final b = c.page.node(box);
      final title = Notebook._titleOrUntitled(_metas[page]?.title ?? '');
      final first = b is BoxRecord
          ? b.snapshotText
                    .split(RegExp(r'\r?\n'))
                    .where((l) => l.trim().isNotEmpty)
                    .firstOrNull ??
                ''
          : '';
      final what = first.isEmpty ? 'a box on "$title"' : 'the box "$first"';
      if (!await confirmBox(what)) return;
      if (_current?.page.id != page || !c.canDelete(box)) {
        final why = _current?.page.id == page ? _whyBoxStays(c.page.node(box)) : null;
        throw NotebookException(why ?? 'That box is not there any more.');
      }
      c.delete(box);
      await _flushSaves();
    }
    await markStewardEntryHandled(binderPath, entryId);
  }
}
