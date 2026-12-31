// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:noted_core/noted_core.dart';

import 'clock.dart';
import 'journal.dart';
import 'remote_driver.dart';
import 'remote_tree.dart';
import 'types.dart';

/// A round can't go on for a reason that isn't an error (a missing folder).
class _PauseRound implements Exception {
  _PauseRound(this.reason);
  final String reason;
}

class _Download {
  _Download(this.file, this.identity);
  final File file;
  final ContentIdentity identity;
}

/// Who has a binder's top-level folder this round, with a host's claims. The
/// one answer is given by [PullEngine._answerTops] or [PullEngine._enter],
/// before any row touches the folder; the only change after it is to [held].
enum _Top {
  /// The journal had it when the round began.
  owned,

  /// The journal didn't have it, but it holds this binder's own file, the same
  /// as the remote's (the state folder was lost, or a first pull was killed).
  recognised,

  /// This round made it, under a claim it still holds.
  made,

  /// Someone else has it, or may: nothing under it is touched this round.
  held,
}

/// A binder folder a round made, with what the round put in it. Its folder
/// records reach the journal only with its first verified file.
class _Made {
  _Made(this.claim, String name, MadeFolder folder) {
    folders[name] = folder;
    pending[foldKey(name)] = name;
  }

  final BinderFolderClaim claim;

  /// The folders the round made, the binder's own first, by relative path.
  final Map<String, MadeFolder> folders = {};

  /// Folder records (as in [Journal.folders]) with no verified file yet.
  final Map<String, String> pending = {};

  /// The files published here and saved in the journal, by relative path.
  final Set<String> files = {};

  /// The journal has the binder folder: its first verified file was saved.
  bool get recorded => files.isNotEmpty;
}

/// A folder found to be a binder's by its binder file: the folder, and that
/// file's path and bytes. As with [_Made], its folder records reach the journal
/// only with its first verified file.
class _Recognised {
  _Recognised(String name, this.folder, this.file, this.identity) : pending = {foldKey(name): name};
  final MadeFolder folder;
  final String file;
  final ContentIdentity identity;

  /// Folder records (as in [Journal.folders]) with no verified file yet, the
  /// binder's own first.
  final Map<String, String> pending;

  /// The files a re-path brought in, by key: the old key, the record as it was
  /// there, and the bytes that moved.
  final Map<String, (String, FileRecord, ContentIdentity)> movedIn = {};
}

enum _Local { absent, aside, same, differs, notFile }

/// What the last full read of a local file that finished found, at [at] (ms).
typedef _Read = ({int at, ContentIdentity identity, FileStamp? stamp});

/// What [PullEngine._confirmMoving] found: the path of a file holding the
/// snapshot's bytes, none (nothing to restore from, or no restore possible), or
/// [wait] (a restore failed this round: try again next round).
class _MoveHolder {
  _MoveHolder(this.path, {required this.wait});
  final String? path;
  final bool wait;
}

/// One of a binder's files as OneDrive lists it: [path] and [identity] say where
/// that very version is on this device, null when it isn't. [isAwaited] is whether
/// a later round may still bring it: false for one that is here, that OneDrive
/// refuses or gives no checksum for, or whose name can't be a file's here.
typedef HeldFile = ({
  String name,
  String? version,
  String? path,
  ContentIdentity? identity,
  bool isAwaited,
});

/// What a [PullEngine] with `binderRoot` holds: every file the binder's folder
/// had when it was listed at [listedAt].
class BinderCopy {
  const BinderCopy({
    required this.name,
    required this.since,
    required this.listedAt,
    required this.files,
  });

  /// The folder's own name.
  final String name;

  /// The folder held exactly this at every moment from [since] to [listedAt].
  /// None is known while [since] is the later one: only a second listing that names
  /// no item shows that the first one's pages belong together, and that nothing
  /// passed through meanwhile, as far as the remote reports it. Several
  /// folders were as their copies say at one moment when all these times overlap.
  final DateTime since;
  final DateTime listedAt;
  final List<HeldFile> files;
}

/// The read-only pull of one remote folder into a working copy (stage 3),
/// through a [RemoteDriver].
///
/// A round has the driver list the remote changes up to a cursor, folds them
/// into the journal's map, derives paths from the tree and applies the difference to
/// the working copy: a state-based reconcile, run on every poll, so a failed
/// step is simply retried. It never reads page content: it moves bytes and
/// compares lengths and hashes. Nothing local is overwritten or deleted unless
/// it still equals what the engine last put there. No network I/O happens
/// under a [FolderLocks] lock.
class PullEngine {
  PullEngine({
    required this.workingCopy,
    required this.stateDir,
    required this.locks,
    required this.driver,
    Clock? clock,
    this.onStep,
    this.claimBinderFolder,
    this.binderRoot = false,
    this.recheckBytes = recheckBytesPerRound,
  }) : _clock = clock ?? const SystemClock(),
       _store = JournalStore(stateDir),
       _blobs = BlobStore(
         Directory('${stateDir.path}${Platform.pathSeparator}base'),
       ),
       _tmpDir = Directory('${stateDir.path}${Platform.pathSeparator}tmp');

  final Directory workingCopy;
  final Directory stateDir;
  final FolderLocks locks;
  final RemoteDriver driver;

  /// The root is one binder's own folder ([buildBinderView]), and a file is the
  /// remote's only while its version is: see [binderCopy]. Needs a driver whose
  /// entries carry a version for every change.
  final bool binderRoot;

  /// A local file of its base's size and time, other than an attachment, is read
  /// again when its last full read is this old.
  static const Duration recheckAfter = Duration(hours: 1);

  /// How many bytes of such files one round reads again, so that a round on a
  /// phone stays short. A larger file is read alone in its turn.
  static const int recheckBytesPerRound = 8 * 1024 * 1024;

  /// [recheckBytesPerRound], less in a test.
  final int recheckBytes;

  /// The full reads of this run, by path; in memory only, so the journal doesn't
  /// change. See [_localState].
  final Map<String, _Read> _reads = {};

  /// When each path was last picked to be read again, by path: the order of the
  /// queue, whether or not the read happened.
  final Map<String, int> _pickedAt = {};

  /// The paths this round reads again.
  Set<String> _recheck = {};

  String get rootItemId => driver.rootId;
  String get _name => driver.displayName;

  /// B1's compare results, by (item id, ETag, local identity); in memory only.
  final Map<String, bool> _compared = {};

  /// How many rounds in a row an item's version moved while it was read, by
  /// case-folded path; in memory only, so the journal doesn't change.
  final Map<String, int> _changedMeanwhile = {};
  bool _changedThisRow = false;

  /// A seam for tests: called at each named step of a round, and free to
  /// throw to stand for a kill there (or to edit a file, as the Files app
  /// would). The core's own hooks are passed through as `replaceBeforePublish`,
  /// `replaceBeforeRestore`, `deleteBeforeDelete` and `deleteBeforeRestore`; `restoreCopy` is before a kept
  /// copy is put back.
  /// Steps: `deltaFetched`, `mapSaved`,
  /// `downloaded`, `blobWritten`, `published`, `journalSaved`, `deleted`,
  /// `repathCopied`, `movingWritten`, `oldDeleted`.
  final void Function(String step)? onStep;

  /// When given (by a host), a pull writes only into a binder folder that the
  /// journal had when the round began, or that the round made itself with
  /// [createFolderExclusiveMade] under the claim this returns for its absolute
  /// path, or that holds the binder's own file with the remote's bytes (the
  /// journal was lost): the files in that one follow the usual rules for files
  /// with no record. Anything else at that name is refused with an issue (move
  /// or rename it to sync this binder) and nothing in it is touched, except that
  /// a plain, empty folder (an interrupted first pull leaves one) is removed and
  /// made again. A null claim (the host holds the name) waits for a later round. A
  /// claim is held until the round ends, and is asked with the made folder's
  /// identity right before each change in it. When null, an existing folder is
  /// adopted.
  final Future<BinderFolderClaim?> Function(String path)? claimBinderFolder;

  /// How long a planned delete must keep being planned before it applies.
  static const Duration deleteDelay = Duration(seconds: 30);

  final Clock _clock;
  final JournalStore _store;
  final BlobStore _blobs;
  final Directory _tmpDir;
  late final BlobStore _keep = BlobStore(
    Directory('${stateDir.path}${Platform.pathSeparator}keep'),
  );
  final StreamController<void> _changes = StreamController<void>.broadcast();

  Journal? _journal;
  bool _started = false;
  Future<RoundResult>? _running;
  Future<void>? _answering;
  SyncStatus _status = const SyncStatus(SyncState.idle);
  List<SyncIssue> _issues = const [];
  List<SyncIssue> _roundIssues = [];
  GuardQuestion? _question;
  Map<String, String> _guardKeys = {};
  RoundResult _cur = RoundResult();
  Set<String> _binderKeys = {};

  /// With a host's claims: this round's answers by folded folder name, and the
  /// folders it made or recognised.
  final Map<String, _Top> _tops = {};
  final Map<String, _Made> _made = {};
  final Map<String, _Recognised> _recognised = {};

  /// Folders the last round recognised, or made and then held, by folded name:
  /// what a replace left set aside there is put back when the next one begins.
  final Map<String, MadeFolder> _sweepNext = {};
  int _tmpCounter = 0;

  /// With [binderRoot], the listed versions the remote gave no file for, since this
  /// engine was made.
  final Set<String> _refused = {};

  /// How many versions the engine keeps as refused.
  int get refusedForTest => _refused.length;

  /// Kept copies whose set-aside file was reported (once per run).
  final Set<String> _asideWarned = {};

  static const String _sep = '/';

  // --- Public API ----------------------------------------------------------

  SyncStatus get status => _status;
  GuardQuestion? get guardQuestion => _question;
  List<SyncIssue> get issues => List.unmodifiable(_issues);
  Stream<void> get changes => _changes.stream;

  RemoteView _viewOf(Journal j) => binderRoot
      ? buildBinderView(j.map, rootItemId, provider: _name)
      : buildView(j.map, rootItemId, provider: _name);

  /// With [binderRoot], what the last listing holds. Null before a listing was
  /// applied whole, and while a later one is only partly applied. The files'
  /// bytes aren't checked: whoever reads them compares the identity.
  BinderCopy? get binderCopy {
    final j = _journal;
    final at = j?.listedAt, since = j?.since;
    if (!binderRoot || j == null || at == null || since == null || j.applying) {
      return null;
    }
    final view = _viewOf(j);
    return BinderCopy(
      name: j.map[rootItemId]?.name ?? '',
      since: DateTime.fromMillisecondsSinceEpoch(since),
      listedAt: DateTime.fromMillisecondsSinceEpoch(at),
      files: [
        for (final d in view.desired.values) _held(d, j.files[d.key]),
        for (final n in view.unusable)
          (
            name: n,
            version: null,
            path: null,
            identity: null,
            isAwaited: false,
          ),
      ],
    );
  }

  HeldFile _held(DesiredFile d, FileRecord? rec) {
    final base = rec?.base;
    final held =
        rec != null &&
        base != null &&
        !rec.retained &&
        rec.itemId == d.item.id &&
        _sameRemote(rec, d.item);
    return (
      name: d.item.name,
      version: _versionOf(d),
      path: held ? _abs(rec.path) : null,
      identity: held ? base : null,
      isAwaited:
          !held &&
          !_refused.contains(_versionOf(d)) &&
          (_journal!.mismatches[d.key] ?? 0) < 3,
    );
  }

  void _refuse(DesiredFile d) {
    if (binderRoot) _refused.add(_versionOf(d));
  }

  static String _versionOf(DesiredFile d) => '${d.item.id} ${d.item.cTag}';

  /// Runs one round. Never overlaps: a call during a round returns the
  /// running one. Never throws; [RoundResult.error] says what stopped it.
  Future<RoundResult> runRound() {
    final running = _running;
    if (running != null) return running;
    final answering = _answering;
    if (answering != null) return answering.then((_) => runRound());
    final f = _runGuarded().whenComplete(() => _running = null);
    return _running = f;
  }

  /// Answers the question: [remove] removes the listed paths here too, else
  /// they are kept here. Only paths still in the plan count. Returns the round
  /// that follows (null if no listed path was still in the plan).
  Future<RoundResult?> answerGuard(GuardQuestion q, {required bool remove}) async {
    // One answer at a time, and never while a round is running.
    while (true) {
      final running = _running;
      if (running != null) {
        await running;
        continue;
      }
      final other = _answering;
      if (other == null) break;
      await other;
    }
    final done = Completer<void>();
    _answering = done.future;
    final j = _journal;
    var any = false;
    try {
      if (j == null) return null;
      // What this answer adds, to take it back if it can't be saved: an answer
      // that is not on disk must not act later.
      final added = <String>[];
      final target = remove ? j.approved : j.kept;
      for (final p in q.paths) {
        final key = _guardKeys[p];
        if (key == null) continue;
        any = true;
        if (target.add(key)) added.add(key);
      }
      if (any) {
        try {
          await _save();
        } catch (_) {
          added.forEach(target.remove);
          rethrow;
        }
        _question = null;
        _notify();
      }
    } finally {
      _answering = null;
      done.complete();
    }
    return any ? await runRound() : null;
  }

  void dispose() {
    _changes.close();
  }

  // --- A round -------------------------------------------------------------

  Future<RoundResult> _runGuarded() async {
    final r = RoundResult();
    _cur = r;
    _setStatus(const SyncStatus(SyncState.running));
    try {
      await _round();
    } catch (e) {
      // What the start of the round listed (a copy put back, say) stays.
      final extra = _roundIssues.where((i) => !_issues.contains(i)).toList();
      if (extra.isNotEmpty) _issues = [..._issues, ...extra];
      if (e is! _PauseRound) r.error = e;
      _setStatus(_statusFor(e));
      return r;
    }
    return r;
  }

  SyncStatus _statusFor(Object e) {
    if (e is SignedOutException || e is RemoteUnauthorized) {
      return const SyncStatus(SyncState.signedOut);
    }
    if (e is JournalUnreadable) {
      return SyncStatus(SyncState.journalUnreadable, e.message);
    }
    if (e is _PauseRound) return SyncStatus(SyncState.paused, e.reason);
    // Never `'$e'` of an unknown type: it can carry an address with a token.
    if (e is RemoteException) return SyncStatus(SyncState.paused, e.message);
    if (e is FileSystemException) {
      return SyncStatus(SyncState.paused, e.message);
    }
    return SyncStatus(
      SyncState.paused,
      'unexpected problem (${e.runtimeType})',
    );
  }

  void _setStatus(SyncStatus s) {
    _status = s;
    _notify();
  }

  void _notify() {
    if (!_changes.isClosed) _changes.add(null);
  }

  void _step(String name) => onStep?.call(name);

  void _issue(String path, String reason) =>
      _roundIssues.add(SyncIssue(path, reason));

  Future<void> _round() async {
    _roundIssues = [];
    if (!await workingCopy.exists()) {
      throw _PauseRound('the $_name folder is missing on this device');
    }
    if (binderRoot) _checkState();
    await _start();
    final j = _journal!;
    final rootGone = SyncStatus(
      SyncState.rootGone,
      'The $_name folder is gone',
    );
    final asked = _clock.now().millisecondsSinceEpoch;
    RemoteFetch? fetched;
    try {
      fetched = await driver.fetch(
        j.map,
        j.deltaLink,
        j.endpoint,
        j.seq,
      );
    } on RemoteNotFound {
      // The listing call itself may be what is missing: is the root gone?
      var gone = false;
      try {
        final root = await driver.root();
        gone = root.deleted || !root.isFolder;
      } on RemoteNotFound {
        gone = true;
      }
      if (!gone) rethrow;
      _setStatus(rootGone);
      return;
    }
    if (fetched == null) {
      _setStatus(rootGone);
      return;
    }
    _roundIssues.addAll(fetched.issues);
    _step('deltaFetched');
    final got = _clock.now().millisecondsSinceEpoch;
    final wasWhole = binderRoot && !j.applying && j.listedAt != null;
    final before = wasWhole ? _contentOf(_viewOf(j), j) : null;
    if (binderRoot) j.applying = true;
    j.map = fetched.map;
    j.deltaLink = fetched.cursor;
    j.endpoint = fetched.endpoint;
    j.seq = fetched.seq;
    final view = _viewOf(j);
    if (_refused.isNotEmpty) {
      _refused.retainAll({for (final d in view.desired.values) _versionOf(d)});
    }
    if (fetched.resync?.uploadDifferences ?? false) {
      // A path missing remotely is kept and listed, never turned into a delete.
      for (final e in j.files.entries) {
        if (!view.desired.containsKey(e.key) &&
            !view.treePaths.contains(e.key) &&
            !view.skippedIds.contains(e.value.itemId) &&
            !view.desired.values.any((d) => d.item.id == e.value.itemId)) {
          j.kept.add(e.key);
        }
      }
    }
    await _save();
    _step('mapSaved');
    try {
      await _sweepLeft();
      await _completeMoving();
      await _apply(view);
      if (binderRoot && _question == null) {
        final same =
            before != null &&
            !fetched.isTouched &&
            before == _contentOf(view, j);
        final since = j.since;
        // Never later than now, after the clock was set back.
        await _finish(j, asked, same && since != null ? min(since, asked) : got);
      }
    } finally {
      await _leaveMade();
      _issues = _roundIssues;
      _notify();
    }
    final mismatching = j.mismatches.values.any((n) => n >= 3);
    if (_question != null) {
      _setStatus(const SyncStatus(SyncState.guardWaiting));
    } else if (mismatching) {
      _setStatus(
        SyncStatus(
          SyncState.paused,
          driver.caps.serverHash
              ? 'downloads keep failing the checksum from $_name'
              : 'downloads keep not matching what $_name lists',
        ),
      );
    } else {
      _setStatus(const SyncStatus(SyncState.idle));
    }
  }

  /// Records that the listing asked for at [asked] is applied whole.
  Future<void> _finish(Journal j, int asked, int since) async {
    final before = (j.listedAt, j.since);
    j
      ..applying = false
      ..since = since
      ..listedAt = asked;
    try {
      await _save();
    } catch (_) {
      j
        ..applying = true
        ..listedAt = before.$1
        ..since = before.$2;
      rethrow;
    }
  }

  /// What the binder's folder holds by [view], as one text to compare.
  String _contentOf(RemoteView view, Journal j) => jsonEncode([
    j.map[rootItemId]?.name,
    [
      for (final d in view.desired.values)
        [d.item.name, d.item.id, d.item.cTag],
    ]..sort((a, b) => a.first!.compareTo(b.first!)),
    [...view.unusable]..sort(),
  ]);

  Future<void> _save() => _store.save(_journal!);

  // --- Start ---------------------------------------------------------------

  // The engine writes and deletes in these, so none may lead elsewhere.
  void _checkState() {
    for (final dir in [stateDir, _tmpDir, _blobs.dir, _keep.dir]) {
      final type = FileSystemEntity.typeSync(dir.path, followLinks: false);
      if (type != FileSystemEntityType.directory &&
          type != FileSystemEntityType.notFound) {
        throw JournalUnreadable('a folder of the sync state is not a folder');
      }
    }
  }

  Future<void> _start() async {
    if (_started) return;
    final loaded = await _store.load();
    _journal = loaded ?? Journal();
    await stateDir.create(recursive: true);
    if (await _tmpDir.exists()) {
      await for (final e in _tmpDir.list(followLinks: false)) {
        try {
          await e.delete(recursive: true);
        } on FileSystemException {
          // Left for the next start.
        }
      }
    } else {
      await _tmpDir.create(recursive: true);
    }
    await _sweepAll();
    await _completeMoving();
    _started = true;
  }

  bool _isAssetsOrTemplates(String name) {
    final n = foldKey(name);
    return n == 'templates' || n.endsWith('.assets');
  }

  /// G15: puts back what a killed replace or delete left set aside, in every
  /// mirrored folder, under the folder's lock.
  Future<void> _sweepAll() => _sweepWhere(
    // With a host's claims, a folder the journal doesn't own is left as it
    // is, whatever its name: a remote binder may have that name too.
    (name) => claimBinderFolder == null || _ownsTopFolder(name),
    [workingCopy],
  );

  /// [_sweepAll] for the folders in [_sweepNext] that the journal owns and that
  /// are still the same folders.
  Future<void> _sweepLeft() async {
    if (_sweepNext.isEmpty) return;
    final left = {..._sweepNext};
    _sweepNext.clear();
    try {
      await _sweepWhere((name) {
        final f = left[foldKey(name)];
        return f != null && _sameFolder(f) && _ownsTopFolder(name);
      }, []);
    } on FileSystemException {
      _sweepNext.addAll(left);
    }
  }

  Future<void> _sweepWhere(bool Function(String name) wanted, List<Directory> dirs) async {
    // Taken in the step that decides to sweep, before any listing (t2c).
    final check = captureCoordinationCheck([workingCopy.path]);
    Future<void> below(Directory d) async {
      await for (final e in d.list(followLinks: false)) {
        if (e is Directory) {
          dirs.add(e);
          await below(e);
        }
      }
    }

    await for (final e in workingCopy.list(followLinks: false)) {
      if (e is! Directory) continue;
      final name = _basename(e.path);
      if (!wanted(name)) continue;
      dirs.add(e);
      if (_isAssetsOrTemplates(name)) {
        await below(e);
        continue;
      }
      await for (final s in e.list(followLinks: false)) {
        if (s is Directory && _isAssetsOrTemplates(_basename(s.path))) {
          dirs.add(s);
          await below(s);
        }
      }
    }
    for (final d in dirs) {
      await _sweepFolder(d, check);
    }
  }

  Future<void> _sweepFolder(Directory d, [CoordinationCheck? taken]) async {
    // The roots over this folder, taken before its lock is awaited (t2c); the
    // caller's earlier check (of the working copy, taken when the round decided
    // to sweep) must hold too, and neither is ever taken again.
    var check = captureCoordinationCheck([d.path]);
    if (taken != null && !taken.holds()) return;
    final rel = _relOf(d.path);
    if (_guarded(rel)) check = check.also(() => _stillMade(rel));
    try {
      await locks.run(
        Directory(_lockDirForAbsDir(d.path)),
        () => sweepAsideFiles(d, extension: '', expect: check),
      );
    } on FileSystemException {
      // Left for the next sweep.
    }
  }

  // --- Paths ---------------------------------------------------------------

  String get _root => workingCopy.absolute.path;

  String _abs(String rel) => rel.isEmpty
      ? _root
      : '$_root${Platform.pathSeparator}${rel.replaceAll('/', Platform.pathSeparator)}';

  String _basename(String p) => p.split(RegExp(r'[\\/]')).last;

  String _relOf(String abs) {
    var r = abs.substring(_root.length);
    while (r.startsWith('/') || r.startsWith(r'\')) {
      r = r.substring(1);
    }
    return r.replaceAll(r'\', '/');
  }

  /// The notebook's own rule for a root-level folder that is not a binder
  /// (exact, case-sensitive): a dot folder, `*.assets` or `templates`.
  bool _notABinderFolder(String name) =>
      name.startsWith('.') || name.endsWith('.assets') || name == 'templates';

  /// The folder whose lock covers [rel]: the binder folder for anything in or
  /// under a root-level folder that is not `templates` or `*.assets` (for the
  /// folder itself too, when [folder]), else the root. Decided by the path
  /// alone, so it stays the same when the binder file has moved or gone.
  String _lockDirFor(String rel, {bool folder = false}) {
    final segs = rel.split('/');
    if (segs.isNotEmpty &&
        (segs.length >= 2 || folder) &&
        !_notABinderFolder(segs[0])) {
      return _abs(segs[0]);
    }
    return _root;
  }

  String _lockDirForRel(String rel) => _lockDirFor(rel);

  String _lockDirForAbsDir(String dirPath) =>
      _lockDirFor(_relOf(dirPath), folder: true);

  // --- Who has a binder's folder -------------------------------------------

  /// Whether the journal owns the top-level folder [name]: it tracks the
  /// folder, or a file record or the pending move lies under it (a journal from
  /// before folders were claimed has adopted files with no folder record).
  /// True of what the journal says, so asked before a round's rows change it;
  /// with claims, nothing under a folder that isn't owned or made is recorded.
  bool _ownsTopFolder(String name) {
    final j = _journal!;
    final k = foldKey(name);
    bool under(String rel) => foldKey(rel.split(_sep).first) == k;
    final m = j.moving;
    return j.folders.containsKey(k) ||
        j.files.keys.any((f) => f.startsWith('$k/')) ||
        j.files.values.any((r) => under(r.path)) ||
        (m != null && (under(m.oldPath) || under(m.newPath)));
  }

  String _takenText(String name) =>
      'A folder named "$name" is already on this device; '
      'move or rename it to sync this binder';

  /// Answers for every binder folder whose answer is known before the round
  /// plans anything: owned, recognised by its binder file, or refused because
  /// something else that isn't an empty folder is there. The others are answered
  /// by [_enter]. May download a binder file to compare; holds no folder lock.
  Future<void> _answerTops(RemoteView view) async {
    if (claimBinderFolder == null) return;
    for (final k in _binderKeys) {
      if (_ownsTopFolder(k)) _tops[k] = _Top.owned;
    }
    for (final d in view.desired.values) {
      final name = d.segs.first;
      final k = foldKey(name);
      if (d.segs.length < 2 || !_binderKeys.contains(k) || _tops.containsKey(k)) continue;
      final path = _abs(name);
      if (!_exists(path) || madeFolderIntact(madeFolder(path))) continue;
      _tops[k] = _Top.held;
      final own = view.desired['$k/$binderFileName'];
      switch (own == null ? false : await _recognise(name, own)) {
        case true:
          _tops[k] = _Top.recognised;
        case false:
          _issue(name, _takenText(name));
        case null:
          _issue(name, 'Can\'t tell yet whether the folder here is this binder; waiting');
      }
    }
  }

  /// Whether the folder [name] is the binder whose own file is [own]: a plain
  /// folder whose binder file is a plain file on this device with the remote's
  /// bytes (they carry the binder's id). Null when the remote's bytes aren't
  /// known this round.
  Future<bool?> _recognise(String name, DesiredFile own) async {
    final folder = madeFolder(_abs(name));
    final rel = '$name$_sep${own.segs.last}';
    final abs = _abs(rel);
    try {
      if (!plainFolder(folder.path) ||
          FileSystemEntity.typeSync(abs, followLinks: false) != FileSystemEntityType.file ||
          notDownloaded(abs) ||
          own.item.size == 0 ||
          !_hasHash(own.item)) {
        return false;
      }
      final identity = await ContentIdentity.ofFile(abs);
      final same = await _equalsRemote(abs, identity, own, rel);
      if (same ?? false) {
        _recognised[foldKey(name)] = _Recognised(name, folder, abs, identity);
      }
      return same;
    } on FileSystemException {
      return false;
    }
  }

  /// Whether rows under the top-level folder [name] may run this round. The
  /// first row that asks for a binder folder nobody has makes it; the answer
  /// then stays for the round. Always yes without a host's claims, and for a
  /// folder that isn't a binder's.
  Future<bool> _enter(String name) async {
    final claimer = claimBinderFolder;
    final k = foldKey(name);
    if (claimer == null || !_binderKeys.contains(k)) return true;
    final known = _tops[k];
    if (known != null) return known != _Top.held;
    _tops[k] = _Top.held;
    final made = await _makeBinderFolder(claimer, name);
    if (made == null) return false;
    _made[k] = made;
    _tops[k] = _Top.made;
    return true;
  }

  /// [_enter] for the row or re-path of [d]. In a folder this round made or
  /// recognised, the binder's own file is recorded before anything else (after
  /// it is published, in a made one, so an interruption later leaves a folder
  /// that [_recognise] knows); without it nothing is published there. A binder
  /// file that is itself moving here still comes last, after the pages of its
  /// old folder (0154).
  Future<bool> _ready(DesiredFile d, RemoteView view) async {
    if (d.segs.length < 2) return true;
    if (!await _enter(d.segs.first)) return false;
    final k = foldKey(d.segs.first);
    bool unrecorded() => _guarded(k) && !_ownsTopFolder(k);
    if (!unrecorded()) return true;
    final own = view.desired['$k/$binderFileName'];
    final j = _journal!;
    if (own == null) return true;
    if (j.files.values.any((r) => r.itemId == own.item.id && !r.retained)) return true;
    _changedThisRow = false;
    await _rowNew(own, null);
    if (!_changedThisRow) _changedMeanwhile.remove(own.key);
    if (unrecorded()) _hold(d.segs.first);
    return _tops[k] != _Top.held;
  }

  /// Makes the binder folder [name] under the host's claim, in place of an
  /// empty one if there is one. Null with an issue, and the claim let go, when
  /// it isn't made.
  Future<_Made?> _makeBinderFolder(
    Future<BinderFolderClaim?> Function(String path) claimer,
    String name,
  ) async {
    final path = _abs(name);
    final changed = 'Something changed on this device while the folder "$name" was being made; it is tried again at the next check';
    final BinderFolderClaim? claim;
    try {
      claim = await claimer(path);
    } on Object catch (e) {
      _issue(
        name,
        'Can\'t make the folder: '
        '${e is FileSystemException ? e.message : 'it could not be reserved'}',
      );
      return null;
    }
    if (claim == null) {
      _issue(
        name,
        'The name "$name" is taken on this device, by another binder or folder in the sidebar or by unsaved edits '
        'Noted keeps. If this stays, remove that one from the sidebar, or rename the binder\'s folder on $_name',
      );
      return null;
    }
    _Made? out;
    try {
      final made = await locks.run(Directory(_lockDirFor(name, folder: true)), () async {
        bool held() => _claimHolds(claim!);
        if (_exists(path) && !await removeEmptyFolder(path, stillAllowed: held)) {
          return (outcome: CreateOutcome.exists, folder: null);
        }
        return createFolderExclusiveMade(path, stillAllowed: held);
      });
      if (made.folder != null) {
        out = _Made(claim, name, made.folder!);
      } else if (!_claimHolds(claim)) {
        _issue(name, changed);
      } else if (made.outcome == CreateOutcome.exists) {
        _issue(name, _takenText(name));
      } else {
        _issue(name, 'Can\'t make the folder: it is busy');
      }
    } on FileSystemException catch (e) {
      _issue(name, 'Can\'t make the folder: ${e.message}');
    } finally {
      if (out == null) _release(claim);
    }
    return out;
  }

  bool _claimHolds(BinderFolderClaim claim) {
    try {
      return claim.valid();
    } on Object {
      return false;
    }
  }

  void _release(BinderFolderClaim claim) {
    try {
      claim.release();
    } on Object {
      // The host's; the other claims are still let go.
    }
  }

  /// The made binder folder [rel] is or lies in, or null.
  _Made? _madeOver(String rel) => _made[foldKey(rel.split(_sep).first)];

  /// Holds the folder [rel] lies in for the rest of the round.
  void _hold(String rel) => _tops[foldKey(rel.split(_sep).first)] = _Top.held;

  /// Whether [_stillMade] has anything to check for [rel]: it is or lies in a
  /// folder this round made or recognised.
  bool _guarded(String rel) =>
      _madeOver(rel) != null || _recognised.containsKey(foldKey(rel.split(_sep).first));

  /// The same folder by identity, or a plain one where the volume gives none.
  bool _sameFolder(MadeFolder f) => f.hasIdentity ? madeFolderSame(f) : plainFolder(f.path);

  /// Whether the folders down to [rel] are the ones [m] made.
  bool _sameFolders(_Made m, String rel) => m.folders.entries.every(
    (f) => (rel != f.key && !rel.startsWith('${f.key}$_sep')) || _sameFolder(f.value),
  );

  /// Whether the folders down to [rel] are the ones this round made, under a
  /// claim still held; or, in a folder it recognised, whether that folder still
  /// holds the binder file it was recognised by. A no holds the binder folder
  /// for the round. Synchronous, for the moment before an OS call. Yes for any
  /// other folder.
  bool _stillMade(String rel) {
    if (!_guarded(rel)) return true;
    final k = foldKey(rel.split(_sep).first);
    if (_tops[k] == _Top.held) return false;
    final m = _made[k];
    final r = _recognised[k];
    final ok = m != null
        ? _claimHolds(m.claim) && _sameFolders(m, rel)
        : _sameFolder(r!.folder) && !notDownloaded(r.file) && _holdsSync(r.file, r.identity);
    if (!ok) _hold(rel);
    return ok;
  }

  /// [_stillMade], and the binder folder still holds what this round put in it:
  /// nothing but its own folders before the first file is recorded, and after
  /// that at least one recorded file (a volume may give a deleted folder's
  /// identity to a new one).
  bool _mayAdd(String rel) {
    if (!_stillMade(rel)) return false;
    final m = _madeOver(rel);
    if (m == null) return true;
    final ok = m.recorded
        ? m.files.any((f) => _exists(_abs(f)) || _asidePresent(_abs(f)))
        : _onlyItsFolders(m);
    if (!ok) _hold(rel);
    return ok;
  }

  /// Whether nothing but the folders the round made is in [m].
  bool _onlyItsFolders(_Made m) {
    try {
      return m.folders.values.every((f) {
        final dir = Directory(f.path);
        return !dir.existsSync() ||
            dir
                .listSync(followLinks: false)
                .every((e) => e is Directory && m.folders.containsKey(_relOf(e.path)));
      });
    } on FileSystemException {
      return false;
    }
  }

  /// Throws unless [_mayAdd]: run immediately before each OS call that
  /// publishes at [rel].
  void _checkMade(String rel) {
    if (!_mayAdd(rel)) {
      throw FileSystemException(
        'this binder\'s folder was changed or is no longer reserved',
        _abs(rel),
      );
    }
  }

  /// The folder records that wait for a verified file, in the binder folder of
  /// key [k] that this round made or recognised. Null for any other folder.
  Map<String, String>? _pendingOf(String k) => _made[k]?.pending ?? _recognised[k]?.pending;

  /// Records the folder [local] under [key]: the only place that does, besides
  /// [_record]. In a folder this round made or recognised the record waits for
  /// [_record], so no journal, in memory or on disk, has a folder there before a
  /// verified file under it. True when the journal changed.
  bool _trackFolder(String key, String local) {
    final pending = _pendingOf(key.split(_sep).first);
    (pending ?? _journal!.folders)[key] = local;
    return pending == null;
  }

  /// Applies [put] (what a row records for the verified file at [rel]) and
  /// saves the journal. In a folder this round made or recognised, the records of
  /// the folders above the file are saved with it, never sooner. False, with
  /// nothing recorded, when that folder isn't the same any more. When the save
  /// fails, what it would have recorded is taken out of memory too ([takeBack]).
  Future<bool> _record(String rel, void Function() put, void Function() takeBack) async {
    if (!_stillMade(rel)) return false;
    final m = _madeOver(rel);
    final pending = _pendingOf(foldKey(rel.split(_sep).first));
    if (pending == null) {
      put();
      await _save();
      return true;
    }
    final folders = _journal!.folders;
    final added = {
      for (final p in pending.entries)
        if (rel.startsWith('${p.value}$_sep')) p.key: p.value,
    };
    folders.addAll(added);
    put();
    try {
      await _save();
    } on Object {
      added.keys.forEach(folders.remove);
      takeBack();
      if (m == null) _hold(rel);
      rethrow;
    }
    added.keys.forEach(pending.remove);
    m?.files.add(rel);
    return true;
  }

  /// Takes the records of the folders this round recognised and then held (one
  /// changed or was exchanged meanwhile, or a save failed) out of the journal
  /// again, so the next one looks at the folder afresh. All of them are this
  /// round's, but for a file a re-path brought in: its record goes back to what
  /// it was while its old file is still there, and else stays while the folder is
  /// the same one (the page's only copy is in it).
  Future<void> _disown() async {
    final j = _journal!;
    var changed = false;
    for (final MapEntry(key: k, value: r) in _recognised.entries) {
      if (_tops[k] != _Top.held) continue;
      final stay = <String>{};
      for (final MapEntry(key: key, value: (oldKey, before, identity)) in r.movedIn.entries) {
        if (!j.files.containsKey(key)) continue;
        final now = j.files[oldKey];
        if ((now == null || now.itemId == before.itemId) && _holdsSync(_abs(before.path), identity)) {
          j.files[oldKey] = before;
        } else if (_sameFolder(r.folder)) {
          stay.add(key);
        }
      }
      bool under(String key, Object _) {
        final mine =
            (key == k || key.startsWith('$k$_sep')) &&
            !stay.any((s) => s == key || s.startsWith('$key$_sep'));
        changed = changed || mine;
        return mine;
      }

      j.folders.removeWhere(under);
      j.files.removeWhere(under);
    }
    if (!changed) return;
    try {
      await _save();
    } on FileSystemException {
      // Gone from memory; the next save that works writes it.
    }
  }

  /// Deletes the file this round just published at [rel] (holding [identity])
  /// in a made folder that has no recorded file, so the folder is empty again
  /// and a later round can make it; then holds the folder for the round. Asks
  /// for the folder's and the file's identity only: a claim that lapsed doesn't
  /// make the file anyone else's.
  Future<void> _unpublish(String rel, ContentIdentity identity) async {
    final m = _madeOver(rel);
    if (m == null || m.recorded) return;
    final abs = _abs(rel);
    try {
      await locks.run(
        Directory(_lockDirForRel(rel)),
        () => deleteFileIfMatches(
          abs,
          identity: identity,
          expect: captureCoordinationCheck([abs]).also(() => _sameFolders(m, rel)),
        ),
      );
    } on FileSystemException {
      // It stays, and the folder is refused from now on.
    }
    _hold(rel);
  }

  /// The end of the round for the folders it made: those below a binder folder
  /// that got no recorded file are removed while empty, so an unrecorded binder
  /// folder is left empty (a later round makes it again), and every claim is
  /// let go.
  Future<void> _leaveMade() async {
    final all = _made.values.toList();
    try {
      await _disown();
      for (final m in all) {
        final below = m.pending.values.where((p) => p.contains(_sep)).toList()
          ..sort((a, b) => b.length.compareTo(a.length));
        for (final rel in below) {
          final f = m.folders[rel]!;
          try {
            await locks.run(
              Directory(_lockDirForRel(rel)),
              () => removeEmptyFolder(
                f.path,
                stillAllowed: () =>
                    _claimHolds(m.claim) &&
                    (f.hasIdentity ? madeFolderSame(f) : _onlyItsFolders(m)),
              ),
            );
          } on FileSystemException {
            // Left as it is.
          }
        }
      }
    } finally {
      for (final m in all) {
        _release(m.claim);
      }
      for (final e in _made.entries) {
        if (_tops[e.key] == _Top.held) _sweepNext[e.key] = e.value.folders.values.first;
      }
      for (final e in _recognised.entries) {
        _sweepNext[e.key] = e.value.folder;
      }
      _made.clear();
      _recognised.clear();
      _tops.clear();
    }
  }

  /// The local path (relative) for the remote path [segs]: folders already
  /// tracked keep their disk spelling.
  String _localPathFor(List<String> segs) {
    final j = _journal!;
    var local = '';
    for (var i = 0; i < segs.length - 1; i++) {
      final key = segs.take(i + 1).map(foldKey).join('/');
      local =
          j.folders[key] ??
          _pendingOf(foldKey(segs.first))?[key] ??
          (local.isEmpty ? segs[i] : '$local$_sep${segs[i]}');
    }
    return local.isEmpty ? segs.last : '$local$_sep${segs.last}';
  }

  bool _exists(String abs) =>
      FileSystemEntity.typeSync(abs, followLinks: false) !=
      FileSystemEntityType.notFound;

  bool _asidePresent(String abs) {
    final f = File(abs);
    final dir = f.parent;
    if (!dir.existsSync()) return false;
    final name = _basename(abs);
    try {
      for (final e in dir.listSync(followLinks: false)) {
        final n = _basename(e.path);
        if ((n.endsWith(asideSuffix) || n.endsWith(verifiedSuffix)) &&
            n.startsWith('$name.')) {
          return true;
        }
      }
    } on FileSystemException {
      return true;
    }
    return false;
  }

  void _changed(String abs) {
    _cur.changedPaths.add(abs);
    if (_basename(abs) == binderFileName) _cur.anyBinderChange = true;
  }

  File _newTmp(String ext) =>
      File('${_tmpDir.path}${Platform.pathSeparator}${++_tmpCounter}.$ext');

  // --- The re-path journal step --------------------------------------------

  Future<bool> _hasIdentity(String abs, ContentIdentity id) async {
    try {
      if (FileSystemEntity.typeSync(abs, followLinks: false) !=
          FileSystemEntityType.file) {
        return false;
      }
      return await ContentIdentity.ofFile(abs) == id;
    } on FileSystemException {
      return false;
    }
  }

  Future<void> _completeMoving() async {
    final j = _journal!;
    final m = j.moving;
    if (m == null) return;
    final rec = j.files[m.oldKey];
    final oldAbs = _abs(m.oldPath);
    final newAbs = _abs(m.newPath);
    final oldGone = !_exists(oldAbs) && !_asidePresent(oldAbs);
    if (rec != null &&
        !j.files.containsKey(m.newKey) &&
        oldGone &&
        await _hasIdentity(newAbs, m.identity)) {
      j.files.remove(m.oldKey);
      rec.path = m.newPath;
      j.files[m.newKey] = rec;
      await _save();
      _notify();
    }
    // Whatever else is left is redone from a fresh snapshot by the plan, but
    // first a file with the snapshot's bytes must be on disk.
    await _settleMoving();
  }

  /// Confirms a file with the entry's bytes is on disk (putting the kept copy
  /// back when no holder has them), then clears the entry and, only when a
  /// holder still holds the bytes at the unlink, deletes the kept copy. With no
  /// holder the entry is cleared and the kept copy stays in `keep/`. Until
  /// confirmed the entry stays.
  Future<void> _settleMoving() async {
    final j = _journal!;
    final m = j.moving;
    if (m == null) return;
    // Taken in the step that decides to sweep (t2c).
    final check = captureCoordinationCheck([_keep.dir.path]);
    String? holder;
    File? keep;
    var cleared = false;
    try {
      // A kept copy left mid-delete is put back first; one whose name was taken
      // is counted under its conflict-copy name.
      await sweepAsideFiles(_keep.dir, extension: '', expect: check);
      // A set-aside kept copy the sweep could not put back (a failure that may
      // pass) is still the snapshot: wait, so the entry is retried next round.
      if (_asideOfKeep(m)) {
        if (_asideWarned.add(m.keep)) {
          _issue(
            m.oldPath,
            "The earlier copy of this page is set aside in Noted's sync folder and can't be put back yet",
          );
        }
        return;
      }
      final h = await _confirmMoving(m);
      if (h.wait) return;
      holder = h.path;
      keep = await _findKeep(m);
      if (holder != null && keep != null) {
        _step('beforeKeepDelete');
        final r = await deleteFileIfMatches(
          keep.path,
          identity: m.identity,
          stillRedundant: () => _holdsSync(holder!, m.identity),
          beforeFinalCheck: (_) async => _step('keepBeforeFinalCheck'),
        );
        if (r.outcome != DeleteOutcome.deleted &&
            r.outcome != DeleteOutcome.absent) {
          return;
        }
        _step('keepDeleted');
        cleared = true;
      } else if (holder == null && keep != null) {
        _issue(
          m.oldPath,
          "The earlier copy of this page is kept in Noted's sync folder",
        );
      }
    } on FileSystemException {
      // The entry and the kept copy stay; the next round confirms again.
      return;
    }
    // No holder, or the holder held the bytes: the entry goes (a throwing save
    // puts it back in memory, and the saved journal still names the move).
    if (holder == null || cleared || keep == null) {
      j.moving = null;
      try {
        await _save();
      } catch (_) {
        j.moving = m;
        rethrow;
      }
    }
  }

  /// Whether a set-aside file of [m]'s kept copy (`<sha>.<n>.cas-old` or
  /// `.cas-verified`) is still in `keep/`.
  bool _asideOfKeep(Moving m) {
    if (!_keep.dir.existsSync()) return false;
    for (final e in _keep.dir.listSync(followLinks: false)) {
      final n = _basename(e.path);
      if (n.startsWith('${m.keep}.') &&
          (n.endsWith(asideSuffix) || n.endsWith(verifiedSuffix))) {
        return true;
      }
    }
    return false;
  }

  /// Whether the file at [abs] is a regular file holding [id], read
  /// synchronously (for a check right before an unlink); any failure is no.
  bool _holdsSync(String abs, ContentIdentity id) {
    try {
      if (FileSystemEntity.typeSync(abs, followLinks: false) !=
          FileSystemEntityType.file) {
        return false;
      }
      if (File(abs).lengthSync() != id.length) return false;
      return ContentIdentity.ofFileSync(abs) == id;
    } on Object {
      return false;
    }
  }

  /// The kept copy of [m]'s snapshot: under its name, or under the
  /// `<sha>-recovered-*` / `<sha>-conflict-*` name a sweep gave it when the name
  /// was taken; null when none holds the bytes.
  Future<File?> _findKeep(Moving m) async {
    final exact = _keep.fileFor(m.keep);
    if (exact.existsSync() &&
        await ContentIdentity.ofFile(exact.path) == m.identity) {
      return exact;
    }
    if (!_keep.dir.existsSync()) return null;
    await for (final e in _keep.dir.list(followLinks: false)) {
      if (e is! File) continue;
      final n = _basename(e.path);
      if (!n.startsWith('${m.keep}-recovered-') &&
          !n.startsWith('${m.keep}-conflict-')) {
        continue;
      }
      if (await ContentIdentity.ofFile(e.path) == m.identity) return e;
    }
    return null;
  }

  /// A `<stem>-recovered-<8 hex><ext>` file beside the old or the new path
  /// holding [m]'s bytes (what an earlier restore published), or null.
  Future<String?> _findRecovered(Moving m) async {
    final oldAbs = _abs(m.oldPath);
    final newAbs = _abs(m.newPath);
    final seen = <String>{};
    for (final dirPath in {File(oldAbs).parent.path, File(newAbs).parent.path}) {
      final dir = Directory(dirPath);
      if (!dir.existsSync()) continue;
      for (final base in {_basename(oldAbs), _basename(newAbs)}) {
        final dot = base.lastIndexOf('.');
        final ext = dot > 0 ? base.substring(dot) : '';
        final stem = dot > 0 ? base.substring(0, dot) : base;
        final pattern = RegExp(
          '^${RegExp.escape(stem)}-recovered-[0-9a-f]{8}${RegExp.escape(ext)}\$',
        );
        for (final e in dir.listSync(followLinks: false)) {
          if (e is! File || !pattern.hasMatch(_basename(e.path))) continue;
          if (!seen.add(e.path)) continue;
          if (await _hasIdentity(e.path, m.identity)) return e.path;
        }
      }
    }
    return null;
  }

  /// Where a file with [m]'s bytes is, putting the kept copy back when no one
  /// has them: the holder's path; no holder (nothing to restore from, or no
  /// restore possible); or wait (a restore failed this round).
  Future<_MoveHolder> _confirmMoving(Moving m) async {
    final oldAbs = _abs(m.oldPath);
    final newAbs = _abs(m.newPath);
    if (await _hasIdentity(newAbs, m.identity)) return _MoveHolder(newAbs, wait: false);
    if (await _hasIdentity(oldAbs, m.identity)) return _MoveHolder(oldAbs, wait: false);
    final recovered = await _findRecovered(m);
    if (recovered != null) return _MoveHolder(recovered, wait: false);
    final j = _journal!;
    // A snapshot that is what OneDrive had needs no restoring: only one with
    // local edits does. Its holder is the base copy when this device has it, a
    // momentary one: the blob is swept at the end of a round when no record
    // has that base. The remote itself is trusted (design note 7).
    final rec = j.files[m.oldKey] ?? j.files[m.newKey];
    if (rec?.base == m.identity) {
      final blob = _blobs.fileFor(m.identity.sha256);
      if (rec!.blob && _holdsSync(blob.path, m.identity)) {
        return _MoveHolder(blob.path, wait: false);
      }
      return _MoveHolder(null, wait: false);
    }
    final keep = await _findKeep(m);
    if (keep == null) {
      _issue(m.oldPath, 'The earlier copy of this page could not be found');
      return _MoveHolder(null, wait: false);
    }
    // Back at the old path if its folder is there and the name is free; else
    // beside it, or beside the new path when the old folder is gone.
    final oldFolderThere = File(oldAbs).parent.existsSync();
    final String name = _basename(oldAbs);
    final dot = name.lastIndexOf('.');
    final ext = dot > 0 ? name.substring(dot) : '';
    final String lockRel = oldFolderThere ? m.oldPath : m.newPath;
    final String folderAbs = oldFolderThere
        ? oldAbs.substring(0, oldAbs.length - name.length)
        : newAbs.substring(0, newAbs.length - _basename(newAbs).length);
    String sibling() =>
        '$folderAbs${conflictCopyName(name, label: 'recovered', extension: ext)}';
    var target = oldAbs;
    if (!oldFolderThere || _exists(oldAbs) || _asidePresent(oldAbs)) {
      target = sibling();
    }
    for (var attempt = 0; attempt < 5; attempt++) {
      final tmp = _newTmp('rs');
      try {
        _step('restoreCopy');
        await keep.copy(tmp.path);
        final dest = target;
        final ok = await locks.run(
          Directory(_lockDirForRel(lockRel)),
          () => publishExclusive(
            tmp,
            dest,
            beforeOsCall: () => _checkMade(_relOf(dest)),
          ),
        );
        if (ok && await _hasIdentity(dest, m.identity)) {
          _changed(dest);
          _issue(
            _relOf(dest),
            'Put back: the new copy of this page changed before the old one was removed',
          );
          return _MoveHolder(dest, wait: false);
        }
      } on FileSystemException {
        return _MoveHolder(null, wait: true);
      } finally {
        _dropTemp(tmp);
      }
      target = sibling();
    }
    return _MoveHolder(null, wait: false);
  }

  /// Under the locks of both paths (in [FolderLocks.keyOf] order, when they
  /// differ: the order a move of the app takes them in),
  /// deletes the old file only if the new one still holds [identity]. Null
  /// when the new one changed: nothing is deleted.
  Future<DeleteResult?> _deleteChecked(
    String oldRel,
    String newRel,
    ContentIdentity identity,
  ) {
    final oldAbs = _abs(oldRel);
    final newAbs = _abs(newRel);
    Future<DeleteResult?> job() async {
      if (!_stillMade(newRel) || !await _hasIdentity(newAbs, identity)) return null;
      return deleteFileIfMatches(
        oldAbs,
        identity: identity,
        stillRedundant: !_guarded(newRel) ? null : () => _stillMade(newRel) && _exists(newAbs),
      );
    }

    final oldDir = Directory(_lockDirForRel(oldRel));
    final newDir = Directory(_lockDirForRel(newRel));
    if (FolderLocks.keyOf(oldDir) == FolderLocks.keyOf(newDir)) {
      return locks.run(oldDir, job);
    }
    final oldFirst = FolderLocks.keyOf(oldDir).compareTo(FolderLocks.keyOf(newDir)) < 0;
    final first = oldFirst ? oldDir : newDir;
    final second = oldFirst ? newDir : oldDir;
    return locks.run(first, () => locks.run(second, job));
  }

  // --- Applying ------------------------------------------------------------

  Future<void> _apply(RemoteView view) async {
    final j = _journal!;
    final now = _clock.now().millisecondsSinceEpoch;
    _roundIssues.addAll(view.issues);
    _binderKeys = {
      ...view.binderKeys,
      for (final e in j.files.entries)
        if (!e.value.retained &&
            e.key.split('/').length == 2 &&
            e.key.endsWith('/$binderFileName'))
          e.key.split('/').first,
    };
    await _answerTops(view);
    j.kept.removeWhere(
      (k) => view.desired.containsKey(k) || !j.files.containsKey(k),
    );
    j.mismatches.removeWhere((k, _) => !view.desired.containsKey(k));
    _recheck = _pickRechecks(view, j, now);

    final desiredIds = <String, String>{
      for (final d in view.desired.values) d.item.id: d.key,
    };

    // --- Plan the re-paths.
    final repaths = <(String, DesiredFile)>[];
    final held = <String>{};
    final heldKeys = <String>{};
    final byId = <String, String>{
      for (final e in j.files.entries)
        if (e.value.itemId != null && !e.value.retained) e.value.itemId!: e.key,
    };
    final keys = view.desired.keys.toList()..sort();
    // Whether the item [id] has a record here and is wanted at another path.
    bool moving(String? id) {
      if (id == null) return false;
      final to = desiredIds[id];
      final from = byId[id];
      return to != null && from != null && from != to;
    }

    for (final k in keys) {
      final d = view.desired[k]!;
      final rec = j.files[k];
      if (rec != null && rec.itemId == d.item.id && !rec.retained) continue;
      final src = byId[d.item.id];
      if (src == null || src == k) continue;
      final occupied = rec != null && !rec.retained;
      // Held only when the item in the way is itself moving (a swap, or a
      // chain that clears once its tail has moved; the tail has a free
      // target, so it moves in this round). A stale record at the
      // target (its item was deleted or replaced) is no obstacle: the row for
      // that path applies, and the old record is dropped when it lasts.
      if (occupied && moving(rec.itemId)) {
        _issue(
          d.path,
          'Moved on $_name, but something is in the way here; waiting',
        );
        held.add(src);
        heldKeys
          ..add(k)
          ..add(src);
        continue;
      }
      if (occupied) continue;
      repaths.add((src, d));
    }

    // A binder folder renamed: moved as a whole, or not at all.
    final heldPrefixes = <String>{};
    bool heldTop(DesiredFile d) =>
        d.segs.length >= 2 && _tops[foldKey(d.segs.first)] == _Top.held;
    // A binder whose new folder is held stays as it is in its old one.
    final renamed = [
      for (final (src, d) in repaths)
        if (src.split('/').length == 2 && src.endsWith('/$binderFileName')) (src.split('/').first, d),
    ];
    void holdRenamed() => heldPrefixes.addAll([
      for (final (from, d) in renamed)
        if (heldTop(d)) from,
    ]);
    holdRenamed();
    repaths.removeWhere((rp) => heldTop(rp.$2));
    final groups = <String, List<(String, DesiredFile)>>{};
    for (final rp in repaths) {
      final sf = rp.$1.split('/');
      final df = rp.$2.key.split('/');
      if (sf.length >= 2 &&
          df.length >= 2 &&
          sf[0] != df[0] &&
          j.files.containsKey('${sf[0]}/$binderFileName') &&
          !j.files['${sf[0]}/$binderFileName']!.retained) {
        (groups['${sf[0]}>${df[0]}'] ??= []).add(rp);
      }
    }
    final inHeldGroup = <String>{};
    for (final g in groups.entries) {
      var blocked = false;
      for (final (src, d) in g.value) {
        final rec = j.files[src]!;
        if (d.isAttachment) continue;
        // An absent old file is no re-path at all (it is handled one by one).
        if (!_exists(_abs(rec.path))) continue;
        final target = _abs(_localPathFor(d.segs));
        if (!_exists(target)) continue;
        // A target that already holds the same bytes (the engine's own copy
        // from a step that was killed) is free.
        if (!await _sameFile(_abs(rec.path), target)) blocked = true;
      }
      if (blocked) {
        final names = g.key.split('>');
        heldPrefixes.addAll(names);
        for (final (src, _) in g.value) {
          inHeldGroup.add(src);
        }
        _issue(
          g.value.first.$2.segs.first,
          'A renamed binder can\'t be moved here: a different file is in the way',
        );
      }
    }

    // --- Plan the deletes.
    final planned = <String>{};
    final mustDropNow = <String>[];
    for (final e in j.files.entries.toList()) {
      final key = e.key;
      final rec = e.value;
      if (view.desired.containsKey(key)) continue;
      final abs = _abs(rec.path);
      if (rec.retained) {
        if (!_exists(abs) && !_asidePresent(abs)) mustDropNow.add(key);
        continue;
      }
      final id = rec.itemId;
      if (id != null && view.skippedIds.contains(id)) continue;
      if (id != null && desiredIds.containsKey(id)) {
        // Its item lives at another path. Until that path carries the item's
        // record the move is pending; after, this is a leftover and goes
        // through the usual delete rules.
        if (j.files[desiredIds[id]!]?.itemId != id) continue;
      }
      if (view.treePaths.contains(key)) {
        _issue(rec.path, 'No longer mirrored; left here');
        continue;
      }
      if (isAttachmentPath(key)) {
        rec.retained = true;
        continue;
      }
      if (j.kept.contains(key)) {
        _issue(rec.path, 'Removed on $_name; kept here');
        continue;
      }
      if (!_exists(abs) && !_asidePresent(abs)) {
        mustDropNow.add(key);
        continue;
      }
      planned.add(key);
    }
    for (final k in mustDropNow) {
      j.files.remove(k);
      j.firstSeen.remove(k);
      j.approved.remove(k);
      j.kept.remove(k);
    }
    j.firstSeen.removeWhere((k, _) => !planned.contains(k));
    j.approved.removeWhere((k) => !planned.contains(k));
    final lasting = <String>[];
    for (final k in planned.toList()..sort()) {
      final first = j.firstSeen.putIfAbsent(k, () => now);
      if (now - first >= deleteDelay.inMilliseconds) {
        lasting.add(k);
      } else {
        _issue(j.files[k]!.path, 'Removed on $_name; waiting to be sure');
      }
    }

    // Nothing under a held binder folder is deleted meanwhile.
    lasting.removeWhere((k) {
      final segs = k.split('/');
      return segs.length >= 2 && heldPrefixes.contains(segs.first);
    });

    // --- The guard.
    _question = null;
    _guardKeys = {};
    final counted = j.files.entries
        .where((e) => !e.value.retained && !isAttachmentPath(e.key))
        .length;
    var exceeds = lasting.length > 10 || lasting.length > 0.2 * counted;
    if (!exceeds) {
      for (final b in _binderKeys) {
        final members = j.files.entries
            .where(
              (e) =>
                  e.key.startsWith('$b/') &&
                  !e.value.retained &&
                  !isAttachmentPath(e.key),
            )
            .map((e) => e.key)
            .toList();
        if (members.isNotEmpty && members.every(lasting.contains)) {
          exceeds = true;
        }
      }
    }
    if (exceeds) {
      final unasked = [
        for (final k in lasting)
          if (!j.approved.contains(k)) k,
      ];
      if (unasked.isNotEmpty) {
        _guardKeys = {for (final k in unasked) j.files[k]!.path: k};
        _question = GuardQuestion(_guardKeys.keys.toList()..sort());
        await _save();
        return;
      }
    }
    await _save();

    // --- Re-paths.
    final ordered = [...repaths]
      ..sort((a, b) {
        int rank((String, DesiredFile) x) =>
            x.$2.segs.length >= 2 && foldKey(x.$2.segs.last) == binderFileName
            ? 1
            : 0;
        final c = rank(a).compareTo(rank(b));
        return c != 0 ? c : a.$2.key.compareTo(b.$2.key);
      });
    for (final (src, d) in ordered) {
      if (inHeldGroup.contains(src) || held.contains(src)) continue;
      if (!await _ready(d, view)) continue;
      await _repath(src, d);
    }
    holdRenamed();
    // A move that is pending (held, or not finished) leaves its old record:
    // say so, every round.
    for (final e in j.files.entries) {
      final rec = e.value;
      final id = rec.itemId;
      if (id == null || rec.retained) continue;
      final to = desiredIds[id];
      if (to == null || to == e.key || j.files[to]?.itemId == id) continue;
      if (_roundIssues.any((i) => i.path == rec.path)) continue;
      _issue(rec.path, 'Moved on $_name; not moved here yet, will retry');
    }

    // --- Files that are new or changed.
    for (final k in keys) {
      final d = view.desired[k]!;
      final first = d.segs.first.toLowerCase();
      if (heldPrefixes.contains(first) && d.segs.length >= 2) continue;
      if (heldKeys.contains(k)) continue;
      if (!await _ready(d, view)) continue;
      final rec = j.files[k];
      // "3 in a row": a row that doesn't meet RemoteChanged starts over.
      _changedThisRow = false;
      if (rec == null || rec.retained) {
        await _rowNew(d, rec);
      } else {
        await _rowKnown(d, rec);
      }
      if (!_changedThisRow) _changedMeanwhile.remove(d.key);
    }

    // --- Lasting deletes.
    for (final k in lasting) {
      final rec = j.files[k];
      if (rec == null) continue;
      if (heldPrefixes.contains(k.split('/').first)) continue;
      await _deleteOne(k, rec);
    }

    await _pruneFolders(view);
    await _listStrays(view);
    // Complete kept copies and orphans are never deleted here: they stay in
    // keep/ (app-private, outside the working copy) until a retention policy
    // exists. Only partial copies go.
    await _keep.sweep(await _keep.completeNames());
    await _blobs.sweep({
      for (final r in j.files.values)
        if (r.blob && r.base != null) r.base!.sha256,
    });
    await _save();
  }

  // --- Rows ----------------------------------------------------------------

  /// Whether [a] and [b] are one file, or two files with the same bytes.
  Future<bool> _sameFile(String a, String b) async {
    try {
      if (FileSystemEntity.typeSync(a, followLinks: false) !=
              FileSystemEntityType.file ||
          FileSystemEntity.typeSync(b, followLinks: false) !=
              FileSystemEntityType.file) {
        return false;
      }
      if (await FileSystemEntity.identical(a, b)) return true;
      return await ContentIdentity.ofFile(a) == await ContentIdentity.ofFile(b);
    } on FileSystemException {
      return false;
    }
  }

  bool _sameRemote(FileRecord r, RemoteEntry e) {
    if (binderRoot) {
      return e.cTag != null &&
          r.cTag == e.cTag &&
          r.hash == e.hash &&
          r.size == e.size;
    }
    if (r.hash != null && e.hash != null) {
      return r.hash == e.hash && r.size == e.size;
    }
    if (r.hash == null && e.hash == null) {
      return r.size == e.size && r.cTag == e.cTag;
    }
    return false;
  }

  /// The entry has a server hash (or is empty), or the driver verifies by
  /// version, so the engine can still tell what it holds.
  bool _hasHash(RemoteEntry e) =>
      !driver.caps.serverHash || e.hash != null || e.size == 0;

  bool _pageLike(DesiredFile d) {
    if (d.isAttachment) return false;
    final n = foldKey(d.segs.last);
    return n.endsWith('.canvas') || n == binderFileName;
  }

  Future<String> _quick(String abs) =>
      QuickXorHash.ofStream(File(abs).openRead());

  /// The files whose size and time are their base's and that are due for a full
  /// read, those picked longest ago first, up to [recheckBytes]. A picked file
  /// goes to the back of the queue, and stays due until a read of it finishes.
  /// Attachments are left out: a pull never replaces one that is here, and
  /// reading them all each hour would read a binder whole.
  Set<String> _pickRechecks(RemoteView view, Journal j, int now) {
    final due = <(int, FileRecord)>[];
    for (final key in view.desired.keys) {
      final rec = j.files[key];
      if (rec == null || rec.retained || rec.base == null) continue;
      if (view.desired[key]!.isAttachment) continue;
      final at = _reads[rec.path]?.at;
      // A time ahead of the clock is one from before it was set back.
      if (at != null && at <= now && now - at < recheckAfter.inMilliseconds) {
        continue;
      }
      due.add((_pickedAt[rec.path] ?? 0, rec));
    }
    due.sort((a, b) => a.$1 != b.$1 ? a.$1.compareTo(b.$1) : a.$2.path.compareTo(b.$2.path));
    final picked = <String>{};
    var left = recheckBytes;
    for (final (_, rec) in due) {
      final st = File(_abs(rec.path)).statSync();
      // Any other file is read by its row as it is.
      if (st.type != FileSystemEntityType.file ||
          st.size != rec.base!.length ||
          st.modified.millisecondsSinceEpoch != rec.mtime) {
        continue;
      }
      if (picked.isNotEmpty && st.size > left) break;
      left -= st.size;
      picked.add(rec.path);
      _pickedAt[rec.path] = now;
    }
    return picked;
  }

  /// A file of its base's size and time counts as the base without being read,
  /// unless this run read it as something else, its identity or finer time
  /// moved since it was read, or it is due again ([_pickRechecks], never an
  /// attachment).
  Future<(_Local, ContentIdentity?)> _localState(
    String rel,
    FileRecord rec,
  ) async {
    final abs = _abs(rel);
    final type = FileSystemEntity.typeSync(abs, followLinks: false);
    if (type == FileSystemEntityType.notFound) {
      return (_asidePresent(abs) ? _Local.aside : _Local.absent, null);
    }
    if (type != FileSystemEntityType.file) return (_Local.notFile, null);
    final base = rec.base;
    final st = await File(abs).stat();
    final mt = st.modified.millisecondsSinceEpoch;
    final quick = base != null && rec.mtime == mt && st.size == base.length;
    // Before the read, so a change during it is seen next time.
    final stamp = fileStamp(abs);
    final last = _reads[rel];
    if (quick && !_recheck.remove(rel)) {
      final read = last?.identity;
      final moved = last?.stamp != null && stamp != null && last!.stamp != stamp;
      if (read == null || (read == base && !moved)) return (_Local.same, base);
    }
    final ContentIdentity ident;
    try {
      ident = await ContentIdentity.ofFile(abs);
    } on Exception {
      // A file that can't be read keeps the answer of its size and time.
      if (quick) return (_Local.same, base);
      rethrow;
    }
    _reads[rel] = (at: _clock.now().millisecondsSinceEpoch, identity: ident, stamp: stamp);
    if (base != null && ident == base) {
      rec.mtime = mt;
      return (_Local.same, ident);
    }
    return (_Local.differs, ident);
  }

  /// Whether the local file at [abs] (identity [ident]) is the remote [d].
  /// With a server hash, by quickXor. Without one (B1), by a version-checked
  /// download to `tmp/` and a [ContentIdentity] compare, remembered in memory
  /// by (item id, ETag, local identity). Null when the answer isn't known this
  /// round: the version moved during the download, or the item was refused.
  Future<bool?> _equalsRemote(
    String abs,
    ContentIdentity ident,
    DesiredFile d,
    String rel,
  ) async {
    final e = d.item;
    if (ident.length != e.size) return false;
    if (driver.caps.serverHash) {
      if (e.hash == null) return e.size == 0;
      return await _quick(abs) == e.hash;
    }
    if (e.size == 0) return true;
    final key = '${e.id}\u0000${e.cTag}\u0000${ident.length}\u0000${ident.sha256}';
    // Without an ETag there is nothing to key a result by.
    final cacheable = e.cTag != null;
    if (cacheable) {
      final known = _compared[key];
      if (known != null) return known;
    }
    final tmp = _newTmp('cmp');
    try {
      await driver.download(e, tmp);
      final remote = await ContentIdentity.ofFile(tmp.path);
      final same = remote == ident;
      if (cacheable) {
        // An older ETag of this item is stale now.
        final prefix = '${e.id}\u0000';
        final current = '$prefix${e.cTag}\u0000';
        _compared.removeWhere(
          (k, _) => k.startsWith(prefix) && !k.startsWith(current),
        );
        _compared[key] = same;
      }
      return same;
    } on RemoteSizeMismatch {
      _countMismatch(d, rel, length: true);
      return null;
    } on RemoteChanged {
      _changedMeanwhileIssue(d, rel);
      return null;
    } on RemoteException catch (x) {
      if (!_itemLevel(x)) rethrow;
      _refuse(d);
      _issue(rel, '$_name refused this file (${x.statusCode}); left alone');
      return null;
    } finally {
      try {
        if (tmp.existsSync()) tmp.deleteSync();
      } on FileSystemException {
        // Swept at the next start.
      }
    }
  }

  /// The version moved while [d] was read: nothing applied, retried next
  /// round, and listed once it has happened 3 rounds in a row.
  void _changedMeanwhileIssue(DesiredFile d, String rel) {
    _changedThisRow = true;
    final n = (_changedMeanwhile[d.key] ?? 0) + 1;
    _changedMeanwhile[d.key] = n;
    if (n >= 3) {
      _issue(rel, '$_name keeps changing this file; not applied');
    }
  }

  /// Records the file at [rel] as [d]'s. With [verify] (a file compared before
  /// the call, by a download that took time), the file is read again first and
  /// must still be [ident] and unchanged until the record's time is taken;
  /// otherwise nothing is recorded and false is returned.
  Future<bool> _adopt(
    DesiredFile d,
    String rel,
    ContentIdentity ident, {
    FileRecord? existing,
    bool verify = false,
  }) async {
    final j = _journal!;
    final abs = _abs(rel);
    final pageLike = _pageLike(d);
    FileStat? before;
    if (verify) {
      try {
        before = await File(abs).stat();
        if (before.type != FileSystemEntityType.file ||
            await ContentIdentity.ofFile(abs) != ident) {
          return false;
        }
      } on FileSystemException {
        return false;
      }
    }
    if (pageLike && !await _blobs.put(File(abs), ident.sha256)) return false;
    final st = await File(abs).stat();
    if (before != null &&
        (st.modified != before.modified || st.size != before.size)) {
      return false;
    }
    final rec = existing ?? FileRecord(path: rel);
    return _record(
      rel,
      () {
        rec
          ..path = rel
          ..itemId = d.item.id
          ..cTag = d.item.cTag
          ..hash = d.item.hash
          ..size = d.item.size
          ..base = ident
          ..blob = pageLike
          ..retained = false
          ..mtime = st.modified.millisecondsSinceEpoch;
        j.files[d.key] = rec;
        j.firstSeen.remove(d.key);
        j.mismatches.remove(d.key);
        _changedMeanwhile.remove(d.key);
      },
      () {
        if (existing == null) j.files.remove(d.key);
      },
    );
  }

  Future<void> _rowNew(DesiredFile d, FileRecord? retained) async {
    final j = _journal!;
    final rel = retained?.path ?? _localPathFor(d.segs);
    final abs = _abs(rel);
    final type = FileSystemEntity.typeSync(abs, followLinks: false);
    // In a folder this round made, a file it didn't publish is someone else's.
    if (_madeOver(rel) != null &&
        (type != FileSystemEntityType.notFound || _asidePresent(abs))) {
      _foreign(rel);
      return;
    }
    if (type == FileSystemEntityType.notFound) {
      if (_asidePresent(abs)) {
        _issue(rel, 'Being replaced on this device; waiting');
        return;
      }
      await _publishNew(d, rel, retained);
      return;
    }
    if (type != FileSystemEntityType.file) {
      _issue(rel, 'Something else is already here; left alone');
      return;
    }
    if (!_hasHash(d.item)) {
      _refuse(d);
      _issue(rel, '$_name sent no checksum; left alone');
      return;
    }
    try {
      final ident = await ContentIdentity.ofFile(abs);
      final same = await _equalsRemote(abs, ident, d, rel);
      if (same == null) return;
      if (same &&
          await _adopt(
            d,
            rel,
            ident,
            existing: retained,
            verify: !driver.caps.serverHash,
          )) {
        // Adopted.
      } else if (same) {
        _issue(rel, 'Changed on this device; left alone');
      } else {
        _issue(rel, 'A different file is already here; left alone');
        j.mismatches.remove(d.key);
      }
    } on FileSystemException catch (e) {
      _issue(rel, 'Can\'t read the file here: ${e.message}');
    }
  }

  /// Something this round didn't put there is at [rel] in a folder it made: the
  /// folder is held for the round. With no file recorded in it yet the folder
  /// itself is not the pull's, and later rounds refuse it.
  void _foreign(String rel) {
    final name = rel.split(_sep).first;
    if (_madeOver(rel)!.recorded) {
      _issue(rel, 'Something else is already here; left alone');
    } else {
      _issue(name, _takenText(name));
    }
    _hold(rel);
  }

  /// An error about this one item (a 4xx other than 401 and 429), not about
  /// the connection or the sign-in: the round goes on without the item.
  bool _itemLevel(RemoteException e) {
    final c = e.statusCode;
    return c != null && c >= 400 && c < 500 && c != 401 && c != 429;
  }

  /// Counts a download that failed its checksum or length, and lists it.
  void _countMismatch(DesiredFile d, String rel, {bool length = false}) {
    final n = (_journal!.mismatches[d.key] ?? 0) + 1;
    _journal!.mismatches[d.key] = n;
    _issue(
      rel,
      length
          ? (n >= 3
                ? 'The download keeps not matching the length $_name lists; not applied'
                : 'The download didn\'t match the length $_name lists; trying again next time')
          : n >= 3
          ? 'The download keeps failing $_name\'s checksum; not applied'
          : 'The download failed $_name\'s checksum; trying again next time',
    );
  }

  /// Downloads and checks one item. Null (with an issue listed) when it can't
  /// be applied.
  Future<_Download?> _download(DesiredFile d, String rel) async {
    if (!_hasHash(d.item)) {
      _refuse(d);
      _issue(rel, '$_name sent no checksum; not applied');
      return null;
    }
    final tmp = _newTmp('dl');
    try {
      await driver.download(d.item, tmp);
    } catch (e) {
      try {
        if (tmp.existsSync()) tmp.deleteSync();
      } on FileSystemException {
        // Swept at the next start.
      }
      // A length that differs under the same version counts like a checksum
      // mismatch (0177); a moved version doesn't.
      if (e is RemoteSizeMismatch) {
        _countMismatch(d, rel, length: true);
        return null;
      }
      if (e is RemoteChanged) {
        _changedMeanwhileIssue(d, rel);
        return null;
      }
      if (e is RemoteException && _itemLevel(e)) {
        _refuse(d);
        _issue(rel, '$_name refused this file (${e.statusCode}); left alone');
        return null;
      }
      rethrow;
    }
    _step('downloaded');
    var ok = await tmp.length() == d.item.size;
    if (ok && d.item.hash != null) {
      ok = await _quick(tmp.path) == d.item.hash;
    }
    if (!ok) {
      try {
        await tmp.delete();
      } on FileSystemException {
        // Swept at the next start.
      }
      _countMismatch(d, rel);
      return null;
    }
    _changedMeanwhile.remove(d.key);
    final ident = await ContentIdentity.ofFile(tmp.path);
    if (_pageLike(d)) {
      if (!await _blobs.put(tmp, ident.sha256)) {
        try {
          await tmp.delete();
        } on FileSystemException {
          // Swept at the next start.
        }
        _issue(rel, 'Couldn\'t keep a copy of the download; trying again next time');
        return null;
      }
      _step('blobWritten');
    }
    return _Download(tmp, ident);
  }

  /// G11: makes the folders above [segs], tracking each. False (with an issue)
  /// when a tracked folder is gone or one can't be made.
  Future<bool> _ensureFolders(List<String> segs, String issuePath) async {
    final j = _journal!;
    final made = _made[foldKey(segs.first)];
    var local = '';
    var changed = false;
    for (var i = 0; i < segs.length - 1; i++) {
      final key = segs.take(i + 1).map(foldKey).join('/');
      final tracked = j.folders[key] ?? _pendingOf(foldKey(segs.first))?[key];
      if (tracked != null) {
        local = tracked;
        if (!Directory(_abs(local)).existsSync()) {
          _issue(
            issuePath,
            'The folder was removed on this device; not recreated',
          );
          if (changed) await _save();
          return false;
        }
        continue;
      }
      local = local.isEmpty ? segs[i] : '$local$_sep${segs[i]}';
      final dir = Directory(_abs(local));
      if (made != null) {
        if (!await _makeBelow(made, key, local, issuePath)) return false;
        continue;
      }
      if (!_stillMade(local)) {
        _issue(issuePath, 'This binder\'s folder was changed here meanwhile; waiting');
        if (changed) await _save();
        return false;
      }
      if (!dir.existsSync()) {
        if (_tops[key] == _Top.owned) {
          // Owned by its file records only: gone, as a tracked folder is.
          _issue(
            issuePath,
            'The folder was removed on this device; not recreated',
          );
          return false;
        }
        try {
          dir.createSync();
        } on FileSystemException catch (e) {
          _issue(issuePath, 'Can\'t make the folder: ${e.message}');
          if (changed) await _save();
          return false;
        }
      }
      if (_trackFolder(key, local)) changed = true;
    }
    if (changed) await _save();
    return true;
  }

  /// Makes the folder [local] (key [key]) in the binder folder [made], which is
  /// this round's: one already there is someone else's. It is recorded with its
  /// first verified file. False with an issue when it isn't made.
  Future<bool> _makeBelow(_Made made, String key, String local, String issuePath) async {
    try {
      final r = await locks.run(
        Directory(_lockDirForRel(local)),
        () => createFolderExclusiveMade(_abs(local), stillAllowed: () => _mayAdd(local)),
      );
      switch (r.outcome) {
        case CreateOutcome.created:
          made.folders[local] = r.folder!;
          _trackFolder(key, local);
          return true;
        case CreateOutcome.exists:
          _foreign(local);
        case CreateOutcome.busy:
          _issue(issuePath, 'Can\'t make the folder: it is busy');
      }
    } on FileSystemException catch (e) {
      _issue(issuePath, 'Can\'t make the folder: ${e.message}');
    }
    return false;
  }

  Future<void> _publishNew(
    DesiredFile d,
    String rel,
    FileRecord? retained,
  ) async {
    final made = _madeOver(rel);
    final guarded = _guarded(rel);
    // The folder first: nothing is fetched for a folder that was removed. In a
    // binder folder this round made, the folders below it wait for the
    // download, so an interruption there leaves an empty binder folder.
    if (made == null && !await _ensureFolders(d.segs, rel)) return;
    final dl = await _download(d, rel);
    if (dl == null) return;
    try {
      if (made != null && !await _ensureFolders(d.segs, rel)) return;
      final abs = _abs(rel);
      final lockDir = _lockDirForRel(rel);
      bool published;
      try {
        published = await locks.run(
          Directory(lockDir),
          () => publishExclusive(
            dl.file,
            abs,
            beforeOsCall: () => _checkMade(rel),
          ),
        );
      } on FileSystemException catch (e) {
        _issue(rel, 'Can\'t write the file here: ${e.message}');
        return;
      }
      _step('published');
      if (published) {
        _changed(abs);
        var saved = false;
        try {
          saved = await _adopt(
            d,
            rel,
            dl.identity,
            existing: retained,
            verify: guarded,
          );
        } finally {
          if (!saved) await _unpublish(rel, dl.identity);
        }
        if (!saved && guarded) {
          _issue(rel, 'Changed while it was written here; trying again next time');
          return;
        }
        _step('journalSaved');
        return;
      }
      if (made != null) {
        _foreign(rel);
        return;
      }
      // Someone made the file meanwhile.
      try {
        final now = await ContentIdentity.ofFile(abs);
        if (now == dl.identity) {
          await _adopt(d, rel, now, existing: retained);
        } else {
          _issue(rel, 'A different file is already here; left alone');
        }
      } on FileSystemException catch (e) {
        _issue(rel, 'Can\'t read the file here: ${e.message}');
      }
    } finally {
      _dropTemp(dl.file);
    }
  }

  void _dropTemp(File f) {
    try {
      if (f.existsSync()) f.deleteSync();
    } on FileSystemException {
      // Swept at the next start.
    }
  }

  Future<void> _rowKnown(DesiredFile d, FileRecord rec) async {
    final rel = rec.path;
    final remoteSame = _sameRemote(rec, d.item);
    final (state, ident) = await _localState(rel, rec);
    if (remoteSame) {
      // The record takes the new item only while the local file is the one it
      // describes: otherwise the old record stays, pending and listed.
      var touched = false;
      if (state == _Local.same) {
        if (rec.itemId != d.item.id) {
          rec.itemId = d.item.id;
          touched = true;
        }
        if (rec.cTag != d.item.cTag) {
          rec.cTag = d.item.cTag;
          touched = true;
        }
      }
      if (touched) await _save();
      switch (state) {
        case _Local.same:
          break;
        case _Local.aside:
          _issue(rel, 'Being replaced on this device; waiting');
        case _Local.absent:
          _issue(rel, 'Missing on this device; not restored');
        case _Local.differs:
        case _Local.notFile:
          _issue(rel, 'Changed on this device; not uploaded');
      }
      return;
    }
    // The remote changed.
    switch (state) {
      case _Local.aside:
        _issue(rel, 'Being replaced on this device; waiting');
        return;
      case _Local.absent:
        _issue(rel, 'Missing on this device; $_name\'s version not applied');
        return;
      case _Local.notFile:
        _issue(rel, 'Changed on this device; $_name\'s version not applied');
        return;
      case _Local.differs:
        final abs = _abs(rel);
        final same = ident != null && _hasHash(d.item)
            ? await _equalsRemote(abs, ident, d, rel)
            : false;
        if (same == null) {
          // Not known this round; the compare listed why.
        } else if (same &&
            await _adopt(
              d,
              rel,
              ident,
              existing: rec,
              verify: !driver.caps.serverHash,
            )) {
          // Adopted.
        } else {
          _issue(
            rel,
            'Changed on this device; $_name\'s version not applied',
          );
        }
        return;
      case _Local.same:
        break;
    }
    if (d.isAttachment) {
      // The local file equals its base, which differs from the remote's: a
      // changed attachment is never replaced.
      _issue(rel, 'Differs from $_name\'s file; left alone');
      return;
    }
    final dl = await _download(d, rel);
    if (dl == null) return;
    try {
      final abs = _abs(rel);
      final lockDir = _lockDirForRel(rel);
      final ReplaceResult res;
      try {
        res = await locks.run(
          Directory(lockDir),
          () => replaceIfUnchanged(
            dl.file,
            abs,
            null,
            identity: rec.base,
            expect: !_guarded(rel)
                ? null
                : captureCoordinationCheck([abs]).also(() => _stillMade(rel)),
            beforePublish: () => _step('replaceBeforePublish'),
            beforeRestore: () => _step('replaceBeforeRestore'),
            beforeFinalCheck: (_) async => _step('replaceBeforeFinalCheck'),
          ),
        );
      } on FileSystemException catch (e) {
        _issue(rel, 'Can\'t replace the file here: ${e.message}');
        await _sweepFolder(File(abs).parent);
        return;
      }
      _step('published');
      // A publication that may have landed reaches an open page now, whether
      // or not the journal adopts it (discovery R-8).
      if (res.replaced || res.outcome == ReplaceOutcome.publishedUnconfirmed) {
        _changed(abs);
      }
      if (res.outcome == ReplaceOutcome.publishedUnconfirmed) {
        // Not adopted: the next round compares the file with the remote's and
        // adopts it then.
        _issue(rel, '$_name\'s version may have been applied; checking again');
        for (final kept in [if (res.keptPath != null) res.keptPath!, ...res.alsoKept]) {
          if (!kept.contains('-recovered-')) continue;
          _issue(_relOf(kept), 'Kept as a copy of a version replaced meanwhile');
        }
      } else if (res.replaced) {
        await _adopt(d, rel, dl.identity, existing: rec);
        _step('journalSaved');
        // A file the final check kept (a version written into the set-aside copy):
        // it is a conflict copy of this page, reported like the one below.
        // Only a real kept copy: a plain .cas-verified leftover (a delete that failed)
        // is the sweep's, not a copy of a version.
        for (final kept in [if (res.keptPath != null) res.keptPath!, ...res.alsoKept]) {
          if (!kept.contains('-recovered-')) continue;
          _issue(_relOf(kept), 'Kept as a copy of a version replaced meanwhile');
        }
      } else {
        _issue(rel, 'Changed on this device; $_name\'s version not applied');
        if (res.keptPath != null) {
          _issue(
            _relOf(res.keptPath!),
            'Kept as a copy of a version replaced meanwhile',
          );
        }
      }
    } finally {
      _dropTemp(dl.file);
    }
  }

  // --- Deletes -------------------------------------------------------------

  Future<void> _deleteOne(String key, FileRecord rec) async {
    final j = _journal!;
    final rel = rec.path;
    final abs = _abs(rel);
    final base = rec.base;
    if (base == null) {
      _issue(
        rel,
        'Removed on $_name; not removed here (no earlier version known)',
      );
      return;
    }
    if (!_exists(abs) && _asidePresent(abs)) {
      _issue(rel, 'Being replaced on this device; waiting');
      return;
    }
    final DeleteResult res;
    try {
      res = await locks.run(
        Directory(_lockDirForRel(rel)),
        () => deleteFileIfMatches(
          abs,
          identity: base,
          beforeDelete: () async => _step('deleteBeforeDelete'),
          beforeRestore: () => _step('deleteBeforeRestore'),
        ),
      );
    } on FileSystemException catch (e) {
      _issue(rel, 'Can\'t remove the file here: ${e.message}');
      await _sweepFolder(File(abs).parent);
      return;
    }
    _step('deleted');
    switch (res.outcome) {
      case DeleteOutcome.deleted:
        _changed(abs);
        j.files.remove(key);
      case DeleteOutcome.absent:
        j.files.remove(key);
      case DeleteOutcome.changed:
      case DeleteOutcome.changedKept:
        _issue(
          rel,
          'Removed on $_name; changed on this device, so not removed',
        );
        return;
    }
    j.firstSeen.remove(key);
    j.approved.remove(key);
    await _save();
  }

  // --- Re-path -------------------------------------------------------------

  Future<void> _repath(String srcKey, DesiredFile d) async {
    final j = _journal!;
    if (j.moving != null) {
      _issue(
        j.files[srcKey]!.path,
        'An earlier move is not settled yet; waiting',
      );
      return;
    }
    final rec = j.files[srcKey]!;
    final before = rec.copy();
    final oldRel = rec.path;
    final oldAbs = _abs(oldRel);
    final newRel = _localPathFor(d.segs);
    final newAbs = _abs(newRel);

    if (!_exists(oldAbs)) {
      if (_asidePresent(oldAbs)) {
        _issue(oldRel, 'Being replaced on this device; waiting');
        return;
      }
      // Nothing to move: the new path follows the usual rows.
      if (j.moving?.oldKey == srcKey) j.moving = null;
      j.files.remove(srcKey);
      j.firstSeen.remove(srcKey);
      await _save();
      return;
    }
    final made = _madeOver(newRel);
    if (made != null && (_exists(newAbs) || _asidePresent(newAbs))) {
      _foreign(newRel);
      return;
    }
    if (!_guarded(newRel) &&
        _exists(newAbs) &&
        FileSystemEntity.typeSync(newAbs, followLinks: false) ==
            FileSystemEntityType.file &&
        await FileSystemEntity.identical(oldAbs, newAbs)) {
      // The same file under a spelling the volume folds.
      j.files.remove(srcKey);
      rec.itemId = d.item.id;
      j.files[d.key] = rec;
      await _save();
      return;
    }
    if (!await _ensureFolders(d.segs, newRel)) return;

    final copy = _newTmp('rp');
    try {
      try {
        await File(oldAbs).copy(copy.path);
      } on FileSystemException catch (e) {
        _issue(oldRel, 'Can\'t copy the file to its new place: ${e.message}');
        return;
      }
      final identity = await ContentIdentity.ofFile(copy.path);
      final isAttachment = d.isAttachment || isAttachmentPath(srcKey);
      if (!isAttachment) {
        // A durable copy of the snapshot, before anything can be deleted (an
        // attachment's source is never deleted, so it needs none).
        try {
          _step('beforeKeepPut');
          if (!await _keep.put(copy, identity.sha256)) {
            _issue(oldRel, 'Can\x27t keep a copy before moving it: it changed meanwhile');
            return;
          }
        } on FileSystemException catch (e) {
          _issue(oldRel, 'Can\'t keep a copy before moving it: ${e.message}');
          return;
        }
      }
      final newDir = Directory(_lockDirForRel(newRel));
      String? problem;
      var published = false;
      try {
        problem = await locks.run(newDir, () async {
          if (!_exists(newAbs)) {
            if (_asidePresent(newAbs)) {
              return 'Being replaced on this device';
            }
            published = await publishExclusive(
              copy,
              newAbs,
              beforeOsCall: () => _checkMade(newRel),
            );
            if (!published && !_exists(newAbs)) return 'Can\'t write the file here';
          }
          if (made != null && !published) {
            _hold(newRel);
            return 'Something else is already here';
          }
          if (FileSystemEntity.typeSync(newAbs, followLinks: false) !=
              FileSystemEntityType.file) {
            return 'Something else is already here';
          }
          if (await ContentIdentity.ofFile(newAbs) != identity) {
            return 'A different file is already here';
          }
          return null;
        });
      } on FileSystemException catch (e) {
        problem = 'Can\'t write the file here: ${e.message}';
      }
      if (problem != null) {
        if (published) await _unpublish(newRel, identity);
        _issue(newRel, '$problem; the old copy stays at $oldRel');
        return;
      }
      _step('repathCopied');
      // Records what the copy is. False, with the copy taken back when it was
      // the first file of a folder this round made, when it can't be.
      Future<bool> record(void Function() put, void Function() takeBack) async {
        var saved = false;
        try {
          saved = await _record(newRel, put, takeBack);
        } finally {
          if (!saved) await _unpublish(newRel, identity);
        }
        if (!saved) {
          _issue(newRel, 'Changed while it was being moved; the old copy stays at $oldRel');
        }
        return saved;
      }

      if (isAttachment) {
        // Attachments are copied, never moved: a kept page may still need them.
        _changed(newAbs);
        final moved = rec.copy()
          ..path = newRel
          ..itemId = d.item.id
          ..retained = false;
        final saved = await record(
          () {
            rec.retained = true;
            j.files[d.key] = moved;
          },
          () {
            rec.retained = before.retained;
            j.files.remove(d.key);
          },
        );
        if (saved) _movedIn(d.key, srcKey, before, identity);
        return;
      }
      _changed(newAbs);
      final moving = Moving(
        oldKey: srcKey,
        oldPath: oldRel,
        newKey: d.key,
        newPath: newRel,
        identity: identity,
        keep: identity.sha256,
      );
      if (!await record(() => j.moving = moving, () => j.moving = null)) return;
      _step('movingWritten');
      final DeleteResult? res;
      try {
        res = await _deleteChecked(oldRel, newRel, identity);
      } on FileSystemException catch (e) {
        _issue(oldRel, 'Can\'t remove the old copy: ${e.message}');
        await _sweepFolder(File(oldAbs).parent);
        await _settleMoving();
        return;
      }
      _step('oldDeleted');
      if (res == null) {
        _issue(newRel, 'Changed while it was being moved; both copies stay');
      } else if (res.outcome == DeleteOutcome.deleted ||
          res.outcome == DeleteOutcome.absent) {
        if (res.deleted) _changed(oldAbs);
        j.files.remove(srcKey);
        rec.path = newRel;
        rec.itemId = d.item.id;
        j.files[d.key] = rec;
        _movedIn(d.key, srcKey, before, identity);
        await _save();
      } else {
        _issue(oldRel, 'Changed after it was copied; both copies stay');
      }
      await _settleMoving();
    } finally {
      _dropTemp(copy);
    }
  }

  void _movedIn(String key, String oldKey, FileRecord before, ContentIdentity identity) =>
      _recognised[key.split(_sep).first]?.movedIn[key] = (oldKey, before, identity);

  // --- Folders and strays --------------------------------------------------

  Future<void> _pruneFolders(RemoteView view) async {
    final j = _journal!;
    final needed = view.neededFolders;
    final candidates = j.folders.keys.where((k) => !needed.contains(k)).toList()
      ..sort((a, b) => b.split('/').length.compareTo(a.split('/').length));
    for (final k in candidates) {
      final rel = j.folders[k]!;
      final dir = Directory(_abs(rel));
      if (!dir.existsSync()) {
        j.folders.remove(k);
        await _save();
        continue;
      }
      final lock = _lockDirFor(rel, folder: true);
      bool removed;
      try {
        removed = await locks.run(Directory(lock), () async {
          try {
            dir.deleteSync();
            return true;
          } on FileSystemException {
            return false; // Not empty, or in use.
          }
        });
      } on FileSystemException {
        removed = false;
      }
      if (removed) {
        j.folders.remove(k);
        await _save();
      }
    }
  }

  /// G4's last row: files here that nothing mirrors are left alone, and the
  /// ones that look like pages or binder copies are listed.
  Future<void> _listStrays(RemoteView view) async {
    final j = _journal!;
    final known = {for (final r in j.files.values) foldKey(r.path)};
    final stray = RegExp(r'^noted-binder-.*-[0-9a-f]+\.json$');
    Future<void> scan(Directory d, String prefix) async {
      if (!d.existsSync()) return;
      try {
        await for (final e in d.list(followLinks: false)) {
          if (e is! File) continue;
          final name = _basename(e.path);
          final rel = prefix.isEmpty ? name : '$prefix/$name';
          final n = foldKey(name);
          if (!(n.endsWith('.canvas') || stray.hasMatch(n))) continue;
          if (known.contains(foldKey(rel))) continue;
          if (view.desired.containsKey(foldKey(rel))) continue;
          _issue(rel, 'Not on $_name; left alone');
        }
      } on FileSystemException {
        // Next round.
      }
    }

    await scan(workingCopy, '');
    for (final b in _binderKeys) {
      if (_tops[b] == _Top.held) continue;
      final rel = j.folders[b] ?? b;
      await scan(Directory(_abs(rel)), rel);
    }
  }
}
