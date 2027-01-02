// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io';

import 'package:noted_core/noted_core.dart' show ContentIdentity, NotedPage, PageStore;

/// The pieces of R-1 v5 (failed saves never lose edits) that don't need the
/// notebook: the save chain (L1), the open page's session, the outcome of a
/// recovery write, the retry backoff, error classification and the state the
/// bar shows.

// Errors -----------------------------------------------------------------------

/// Whether [e] says a file is busy for now: held by another program (a sync
/// client, an antivirus scan) or locked. Windows 32 (sharing violation) and 33
/// (lock violation); POSIX EAGAIN and EBUSY. [os] is for tests (`windows`,
/// `macos`, `linux`); it defaults to the platform the app runs on.
bool isBusyError(Object e, {String? os}) {
  if (e is! FileSystemException) return false;
  final code = e.osError?.errorCode;
  if (code == null) return false;
  final platform = os ?? Platform.operatingSystem;
  if (platform == 'windows') return code == 32 || code == 33;
  if (code == 16) return true; // EBUSY
  return code == (platform == 'macos' ? 35 : 11); // EAGAIN
}

/// A plain reason for [e], fit to show the user: the operating system's own
/// words when it has them.
String describeError(Object e) {
  if (e is FileSystemException) {
    final os = e.osError?.message.trim();
    if (os != null && os.isNotEmpty) {
      return os.endsWith('.') ? os.substring(0, os.length - 1) : os;
    }
    if (e.message.isNotEmpty) return e.message;
  }
  return 'an unexpected error';
}

// The save chain (L1) ----------------------------------------------------------

/// The guards that code never waits on a queue it runs on (G1–G3) that
/// failed in this isolate, each with its stack: an assert's error can be
/// caught on the way, so a test also looks here. Filled in debug and test
/// builds only.
final List<String> guardTripsForTest = [];

/// For an assert: [ok], recording [what] in [guardTripsForTest] when false.
bool guardHolds(bool ok, String what) {
  if (!ok) guardTripsForTest.add('$what\n${StackTrace.current}');
  return ok;
}

class _Job {
  _Job(this.pages);
  final Set<String> pages;
}

class _Root {
  Future<void> tail = Future<void>.value();
  final Set<_Job> live = {};
  bool detached = false;
  final Completer<void> detachedSignal = Completer<void>();
}

/// Saves and other writes run one after another, so an older version never
/// lands last (L1). A job that hangs can be left behind with [detach]: later
/// jobs then wait only on a new chain, and everything that waited for the old
/// one is released.
class SaveChain {
  _Root _root = _Root();

  /// Counts the detaches: a job queued before one is older than the chain it
  /// runs beside.
  int generation = 0;

  /// Called when a job of a detached chain ends, with the pages it declared.
  /// Not called for a job that ended before the chain was detached.
  void Function(Set<String> pages)? onDetachedJobEnded;

  /// Runs [job] after the jobs queued so far and before any later one. [pages]
  /// are the pages it works on, for [detach].
  ///
  /// G2: never from inside a job, which would wait on itself if it awaited
  /// the result (asserted), unless [nested]: the caller doesn't await it.
  Future<T> run<T>(Future<T> Function() job, {Set<String> pages = const {}, bool nested = false}) {
    assert(guardHolds(nested || !insideJob, 'G2: a save-chain job queued another job on the chain'));
    final root = _root;
    final j = _Job(pages);
    root.live.add(j);
    final c = Completer<T>();
    root.tail = root.tail.then((_) async {
      final token = _InJob();
      try {
        c.complete(await runZoned(job, zoneValues: {this: token}));
      } on Object catch (e, s) {
        c.completeError(e, s);
      } finally {
        token.active = false;
        root.live.remove(j);
        if (root.detached && pages.isNotEmpty) onDetachedJobEnded?.call(pages);
      }
    });
    return c.future;
  }

  /// Whether the current code runs inside a job of this chain (any chain
  /// root). A job that queued another on the chain and waited would wait on
  /// itself; such code runs inline instead.
  bool get insideJob => (Zone.current[this] as _InJob?)?.active ?? false;

  /// Runs [fn] outside every job of this chain, and outside the zone marks
  /// [alsoClear] names: for work a job starts and doesn't await (a timer, an
  /// unawaited check). The caller reads [insideJob] first if it needs it.
  T spawnOutside<T>(T Function() fn, {Iterable<Object> alsoClear = const []}) =>
      runZoned(fn, zoneValues: {this: null, for (final k in alsoClear) k: null});

  /// Completes when everything queued so far has finished, or when the chain
  /// is detached.
  ///
  /// G1: never awaited inside a job, which includes itself (asserted).
  Future<void> get idle {
    assert(guardHolds(!insideJob, 'G1: a save-chain job waits for the chain to be idle'));
    final r = _root;
    return Future.any([r.tail, r.detachedSignal.future]);
  }

  /// Whether no job is queued or running.
  bool get isIdle => _root.live.isEmpty;

  /// Leaves the jobs on the chain behind: [idle] of the old chain completes,
  /// and later jobs run on a new one. Returns, for each page the old jobs
  /// still working declared, how many of them declared it.
  Map<String, int> detach() {
    final r = _root;
    final pages = <String, int>{};
    for (final j in r.live) {
      for (final p in j.pages) {
        pages[p] = (pages[p] ?? 0) + 1;
      }
    }
    r.detached = true;
    generation++;
    if (!r.detachedSignal.isCompleted) r.detachedSignal.complete();
    _root = _Root();
    return pages;
  }
}

// The open page's session ------------------------------------------------------

/// What one opening of a page keeps about its saves. Every L1 job and every
/// recovery write carries its session; a result is applied to the session it
/// came from, never by page id.
class SaveSession {
  SaveSession(this.pageId);

  final String pageId;

  /// Incremented on each change of the page.
  int seq = 0;

  /// Raised by Discard: a write of an older snapshot is dropped.
  int floor = 0;

  /// The newest snapshot a kept write holds.
  int newestWritten = 0;

  /// The recovery generations this session wrote, by the snapshot they hold.
  final Map<String, int> own = {};

  /// The boxes whose files this session moved between the page and its folder,
  /// as they embed them. Undo and Redo go between the two forms, so these files
  /// may be nowhere else.
  final List<NotedPage> embedded = [];

  /// The last snapshot in which such a box came back or changed: until it is
  /// saved, each save looks for the files of [embedded] in the folder.
  int touched = 0;

  /// What a save has to look for besides the file it replaces.
  List<NotedPage> get atRisk => touched > 0 ? embedded : const [];

  /// Set when the session is over (the page was closed).
  bool ended = false;

  /// Set when a save landed after Discard raised the floor (it was already
  /// writing): those changes are part of the page as it reopens.
  bool landedPastFloor = false;

  /// How many saves are queued or have not returned.
  int saves = 0;

  /// The newest snapshot that a save landed.
  int landed = 0;

  /// What the last save that landed put in the page's file ([published] is already the
  /// next save's).
  String? landedText;

  /// How many saves have not returned in time and are still running or queued:
  /// until they do, what is typed is kept for recovery as it would be saved.
  int slowSaves = 0;

  /// What the last save is putting, or has put, in the page's file: snapshot `seq`
  /// of the page, over the text `over`, which was read as `base` (null for a page
  /// that was not open). Which of the two the file holds is not known until the save
  /// returns, nor after it when the publish gave no answer, so what is kept
  /// meanwhile is right for both, and the file is merged as `mergeBaseInDoubt` says
  /// while `base` is still the page's base. It stays when the save has returned: a
  /// keep that began before that is still over the text before.
  ({int seq, NotedPage page, String over, String text, NotedPage? base})? published;

  /// The page as it was last left, and the file text it was taken against (moved
  /// on by a save of this session that lands): what a save writes that comes to
  /// its turn after the page closed, whatever it was queued with.
  ({int seq, NotedPage page, String? over})? last;

  /// The keep of that kind that is running, and whether another is due after it.
  Future<void>? keeping;
  bool keepAgain = false;

  /// The landed save whose kept generations are due to go, and whether that runs.
  ({PageStore store, NotedPage saved, int upTo})? retireDue;
  bool retiring = false;
}

// Recovery outcomes -------------------------------------------------------------

enum KeepKind {
  /// The edits are in the recovery folder.
  kept,

  /// The recovery write failed.
  failed,

  /// Nothing was written: a merge would have lost an edit, an entry that isn't
  /// ours is in the way, or recovery isn't usable.
  refused,

  /// A newer snapshot is already kept (or Discard overtook this one).
  dropped,
}

class KeepOutcome {
  const KeepOutcome(this.kind, {this.cause, this.why, this.gen, this.discardedSnapshot = false});

  final KeepKind kind;

  /// The generation written, for [KeepKind.kept].
  final String? gen;

  /// The error behind [KeepKind.failed].
  final Object? cause;

  /// A plain reason for [KeepKind.refused] and [KeepKind.failed].
  final String? why;

  /// A write of a snapshot that Discard threw away: not kept, and not a
  /// failure either; it is never safe to rely on.
  final bool discardedSnapshot;

  /// Whether the edits are safe: kept, or a newer kept write holds them.
  bool get safe => kind == KeepKind.kept || (kind == KeepKind.dropped && !discardedSnapshot);

  static const kept = KeepOutcome(KeepKind.kept);
  static const dropped = KeepOutcome(KeepKind.dropped);
  static const discarded = KeepOutcome(KeepKind.dropped, discardedSnapshot: true);
}

/// How a save of the open page ended.
enum SaveEnd { landed, failed, blocked, skipped }

class SaveResult {
  const SaveResult(this.end, [this.keep, this.identity, this.keepsChanging = false]);

  final SaveEnd end;

  /// The identity of the file as written, set when [end] is [SaveEnd.landed]
  /// and the caller asked for it (or the change feed is live).
  final ContentIdentity? identity;

  /// Set when the save gave up because the file kept changing.
  final bool keepsChanging;

  /// What happened to the edits when [end] is [SaveEnd.failed] or blocked.
  final KeepOutcome? keep;
}

// Backoff -----------------------------------------------------------------------

/// Tries again after a growing wait: [first], then twice as long each time, up
/// to [max]. [reset] starts over (a save landed).
class SaveBackoff {
  SaveBackoff({
    this.first = const Duration(seconds: 2),
    Duration max = const Duration(seconds: 30),
    required this.onTick,
  }) : max = max < first ? first : max;

  final Duration first;
  final Duration max;
  final void Function() onTick;

  Timer? _timer;
  Duration? _delay;

  /// The wait now scheduled or last used; null after [reset].
  Duration? get delay => _delay;

  bool get scheduled => _timer?.isActive ?? false;

  /// All the waits from the first up to and including the longest.
  Duration get growth {
    var sum = first;
    for (var d = first; d < max;) {
      d = d * 2 > max ? max : d * 2;
      sum += d;
    }
    return sum;
  }

  /// Starts the wait for the next try, if none is running.
  void schedule() {
    if (scheduled) return;
    final next = _delay == null ? first : _delay! * 2;
    _delay = next > max ? max : next;
    _timer = Timer(_delay!, () {
      _timer = null;
      onTick();
    });
  }

  /// Forgets the growth and any wait.
  void reset() {
    _timer?.cancel();
    _timer = null;
    _delay = null;
  }

  /// Cancels the wait but keeps the growth (a try is being made now).
  void cancelWait() {
    _timer?.cancel();
    _timer = null;
  }

  void dispose() => reset();
}

// What the bar shows ------------------------------------------------------------

/// Said when what was changed last could not be kept in recovery yet.
const String latestOnlyHere = 'Your latest changes are in this window only: keep Noted open. Noted keeps trying to save them.';

enum TroubleKind {
  /// Nothing to show.
  saved,

  /// The save failed; the edits are kept in recovery (state 2).
  failing,

  /// The save and the recovery write both failed (state 4).
  recoveryFailing,

  /// The page is a read-only preview of kept changes that can't be saved yet.
  preview,
}

/// The state of the open page's saves, for the bar (an immutable snapshot).
class TroubleState {
  const TroubleState(
    this.kind, {
    this.pageId,
    this.title = '',
    this.reason = '',
    this.advice = '',
    this.canDiscardKept = false,
    this.canSaveCopy = true,
    this.apart = false,
    this.kept,
  });

  static const saved = TroubleState(TroubleKind.saved);

  final TroubleKind kind;
  final String? pageId;
  final String title;

  /// Why, in plain words.
  final String reason;

  /// What to do about the cause (state 4), or empty.
  final String advice;

  /// A preview that can't land offers "Discard kept changes".
  final bool canDiscardKept;

  /// False where there is no folder picker (mobile).
  final bool canSaveCopy;

  /// A preview of edits that wait for another page than the listed one.
  final bool apart;

  /// Whether what the page holds is in recovery ([TroubleKind.failing]): true once
  /// it is, false while it is not yet, null when nothing was said about it.
  final bool? kept;

  bool get isTrouble => kind != TroubleKind.saved;

  @override
  bool operator ==(Object other) =>
      other is TroubleState &&
      other.kind == kind &&
      other.pageId == pageId &&
      other.reason == reason &&
      other.advice == advice &&
      other.canDiscardKept == canDiscardKept &&
      other.apart == apart &&
      other.kept == kept &&
      other.title == title;

  @override
  int get hashCode =>
      Object.hash(kind, pageId, reason, advice, canDiscardKept, apart, kept, title);
}

/// A question the notebook asks the user, answered by the window.
enum UserQuestion {
  /// Leaving a page whose edits aren't safe anywhere ("Your changes will be
  /// lost"). True: leave anyway.
  leaveAndLose,

  /// Leaving while changes of pages that aren't open (a title, a background) aren't
  /// saved: a copy of a page wouldn't keep them. True: leave anyway.
  leaveAndLoseSettings,

  /// Deleting a page that has changes that couldn't be saved. True: delete
  /// them too.
  deleteKept,

  /// Throwing away the changes of the open page that couldn't be saved (its bar's
  /// Discard changes). True: discard.
  discardChanges,

  /// Discarding the changes kept for a page that can't be saved. True: discard.
  discardKept,

  /// Discarding the open page's changes after a save that gave no answer: some may
  /// be in the page's file, and stay there. True: discard.
  discardUnsure,

  /// Discarding edits that only wait for their own page, while a copy of it is
  /// listed (the title is the page and its place). True: discard.
  discardWaiting,

  /// Discarding cover changes of a binder that aren't saved (Use this binder,
  /// removing the binder). True: discard.
  discardCoverChanges,

  /// Leaving with a cover change that could not be written. True: leave.
  leaveCoverUnsaved,

  /// Leaving while the list of binders and page folders can't be written (the
  /// title is what a restart loses, as sentences). True: leave.
  leaveListUnsaved,

  /// Leaving with a cover change that was published at quit and couldn't be
  /// confirmed: its notice would go with the window. True: leave.
  leaveCoverUnsure,

  /// Deleting a copy of a binder file. True: delete.
  deleteBinderCopy,

  /// Deleting the only readable copy of a binder file. True: delete.
  deleteOnlyBinderCopy,

  /// Removing a held binder whose folder has changes kept in recovery (the
  /// title is how many pages). They stay kept. True: remove.
  removeWithKeptChanges,

  /// As [removeWithKeptChanges], when changes of another binder, which had the folder
  /// before, are kept there too (the title is the whole text). True: remove.
  removeWithOthersKept,

  /// Removing a binder or folder while titles typed for its pages wait for it (the
  /// title names each in quotes). True: remove, and lose them.
  removeWithHeldTitles,

  /// Leaving with titles typed for pages whose folder is away, when they couldn't be
  /// saved on this device either (the title names each in quotes). True: leave, and lose them.
  leaveTitles,

  /// Deleting a page that has an AI write held back (0229, amended). True:
  /// delete it too.
  deleteHeldAiWrite,

  /// Deleting a page that has waiting edits and an AI write held back. True:
  /// delete both.
  deleteKeptAndHeldAiWrite,

  /// Deleting an AI write held back, from its row under "Can't open". True:
  /// delete.
  discardHeldAiWrite,

  /// Opening a binder whose folder recovery keeps edits for (the title says so). True: open
  /// it, which puts them back into it.
  openWithKeptEdits,

  /// Opening the folder a listed binder is in now, when Noted can't tell it from a copy and
  /// something waits for the binder (the title says so). True: list it there, with that.
  openWhereChangesWait,

  /// Discarding all the edits kept for a folder (the title says which). True: discard.
  discardFolderEdits,

  /// Deleting a page save that was never finished, from its row under "Can't
  /// open". The question is given the title in quotes with the date and time,
  /// for two saves of one page can be listed. True: delete.
  deleteUnfinishedSave,
}

/// A page whose edits were put in recovery on leaving it: the window shows a
/// notice for about 30 seconds, with Show.
class KeptNotice {
  const KeptNotice({
    required this.pageId,
    required this.title,
    required this.reason,
    this.promise,
  });

  final String pageId;
  final String title;
  final String reason;

  /// What is promised about the kept edits, when the folder is held (the
  /// banner's words, a sentence); null: saving is tried again.
  final String? promise;
}

// Marks the code of one running chain job; cleared when the job ends, so a
// timer or future made inside it and run later is not "inside" any more.
class _InJob {
  bool active = true;
}
