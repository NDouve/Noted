// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

part of 'notebook.dart';

// Binder folders: who may take one (every way a binder folder is made, opened
// or listed holds a [FolderClaim] on it), and which jobs may still run at one.

/// What a folder is being taken for.
enum _FolderUse {
  /// A new name: nothing may be there, listed there or kept for it.
  name,

  /// A folder the user picked, being made into a binder.
  making,

  /// A folder with a binder in it, being listed.
  adding,

  /// A folder of standalone pages, or the default binder folder.
  pages,
}

/// A folder one caller has taken, from before anything is made or listed there
/// until it is listed (or given up). While it is held, no other creation, open,
/// discovery or sync pull takes the folder.
final class FolderClaim {
  FolderClaim._(this._notebook, this.path, this._key, this._use, this._kept);

  final Notebook _notebook;
  final String path;
  final String _key;
  final _FolderUse _use;

  // What recovery reserved when the name was chosen, for a new name; dropped once
  // the folder holds its binder file, which reserves it from then on.
  FolderReservations? _kept;

  // Why the folder may not become a new binder, when that was known from the start.
  NotebookException? _refusal;
  final Completer<void> _done = Completer<void>();

  // Ends this creation's turn at naming (see [_namingTurn]).
  void Function()? _endTurn;

  /// The folder, once this claim's caller has made it.
  MadeFolder? made;

  bool get _held => identical(_notebook._claims[_key], this);

  /// Why nothing may be made or published at [path] now, or null. Synchronous:
  /// the last thing asked before an OS call.
  NotebookException? problem() {
    if (!_held || _notebook._disposed) return const NotebookException('Noted no longer holds that folder. Try again.');
    if (_notebook._pullOnly(path)) return NotebookException(_notebook.pullOnlyMessageFor(path));
    if (!_notebook._mayTouch(path)) return NotebookException(_notebook._untestedMessage(path));
    if (_refusal != null) return _refusal;
    final kept = _kept;
    if (kept == null) return null;
    if (!_notebook._reservationsHold(kept)) return Notebook._keptEditsRefusal;
    if (kept.reserves(path)) return NotebookFolders._editsKeptThere;
    return null;
  }

  bool valid() => problem() == null;

  // The binder file is in the folder: what recovery reserves no longer matters.
  void _filled() {
    _refusal = null;
    _kept = null;
    _endTurn?.call();
  }

  /// Lets the folder go. Does nothing if it was let go before, also when
  /// someone else has taken it since.
  void release() {
    if (_held) _notebook._claims.remove(_key);
    _endTurn?.call();
    if (!_done.isCompleted) _done.complete();
  }
}

/// The free names in one folder, for a folder Noted is about to name.
final class FolderNames {
  FolderNames._(this._notebook, this._parent, this._kept, this._there);

  final Notebook _notebook;
  final String _parent;
  final FolderReservations? _kept;

  // What the parent held when it was listed, folded to lower case: also on a
  // case-sensitive disk, a name that differs only in case is taken.
  final Set<String> _there;

  /// Takes the folder [name], or null when the name is taken: on disk, by a
  /// listed or default folder, by another claim, by a folder a binder left, or
  /// by an edit recovery keeps for it.
  FolderClaim? claim(String name) {
    if (_there.contains(name.toLowerCase())) return null;
    return _notebook._claimFolder('$_parent${Platform.pathSeparator}$name', _FolderUse.name, kept: _kept);
  }
}

/// Test seams of the creation of binder folders.
final class FolderSeams {
  /// Called with the path just before a new folder is made, once its name is taken.
  Future<void> Function(String path)? beforeCreate;

  /// Stands in for the listing of the folder new ones are made in.
  Stream<FileSystemEntity> Function(Directory dir)? list;

  /// Applies the long-path budget of Windows on every platform.
  bool budgetAnywhere = false;
}

/// Binder folders: the claims, a new folder and its first binder file, and the
/// check of every folder job's turn.
extension NotebookFolders on Notebook {
  // The key of [path]'s claim, folded to lower case on every platform: a
  // case-insensitive disk holds only one of two such names.
  static String _claimKey(String path) => Notebook._key(_normalizePath(path)).toLowerCase();

  // Whether anyone holds [path].
  bool _claimed(String path) => _claims.containsKey(_claimKey(path));

  /// How many folders are claimed now.
  @visibleForTesting
  int get claimsForTest => _claims.length;

  // The one way to take a folder: a claim on [path], or null when it is taken.
  // Synchronous, so nothing changes between the check and the claim.
  FolderClaim? _claimFolder(String path, _FolderUse use, {FolderReservations? kept}) {
    path = _normalizePath(path);
    final key = _claimKey(path);
    if (_claims.containsKey(key)) return null;
    if (use == _FolderUse.name) {
      if (_nameKept(path, kept)) return null;
    } else {
      // A folder that is there again is taken for what it holds now.
      if (Directory(path).existsSync()) _leftFolders.remove(Notebook._key(path));
    }
    return _claims[key] = FolderClaim._(this, path, key, use, kept);
  }

  // Whether a new folder may not be named [path], whatever is on disk: a listed
  // or default folder is there or inside it (its disk may be away), a binder
  // left it in this session, or recovery keeps an edit for it.
  bool _nameKept(String path, FolderReservations? kept) {
    bool at(String? p) => p != null && FolderReservations.within(_normalizePath(p), path);
    return _binders.keys.any(at) ||
        _folders.keys.any(at) ||
        at(defaultFolderPath) ||
        at(defaultBinderFolderPath) ||
        at(settings?.defaultPageFolder) ||
        _leftFolders.containsKey(Notebook._key(path)) ||
        (kept?.reserves(path) ?? false) ||
        _editKeptFor(path);
  }

  // Whether recovery holds an edit for a folder at or under [path], as last listed.
  bool _editKeptFor(String path) => _recovery?.indexEntries.any((e) => FolderReservations.within(e.folder, path)) ?? false;

  static const _beingMade = NotebookException('That folder is being made into a binder. Try again.');
  static const _beingOpened = NotebookException('That folder is being opened. Try again.');

  // A recovery entry names the folder the user picked: replayed, its page would
  // land in the new binder.
  static const _editsKeptThere = NotebookException(
    'Noted keeps unsaved edits for that folder, and a new binder there would take them in. Choose another folder.',
  );

  // Takes the folder [path] for [use], or refuses. An open waits for another one
  // of the same kind, whose caller then finds the folder listed.
  Future<FolderClaim> _takeFolder(String path, _FolderUse use) async {
    while (true) {
      final claim = _claimFolder(path, use);
      if (claim != null) return claim;
      final other = _claims[_claimKey(path)];
      if (other == null || other._use == _FolderUse.name || other._use == _FolderUse.making) throw _beingMade;
      if (other._use != use) throw _beingOpened;
      await other._done.future;
    }
  }

  // Reads what recovery reserves for [claim], a folder the user picked to make a
  // binder in. A refusal is only for making one: a binder that is there after all
  // is opened with its own kept edits. The caller has the turn at naming.
  Future<void> _readKeptFor(FolderClaim claim) async {
    try {
      claim._kept = await _reservationsForNames();
    } on NotebookException catch (e) {
      claim._refusal = e;
    }
  }

  // What recovery keeps, for a new folder's name (0300). Null when this
  // notebook has no recovery store. Refused while the recovery lock is not held
  // or when a file can't be read now. Waits for the recovery chain, never under
  // a folder lock.
  Future<FolderReservations?> _reservationsForNames() async {
    final rec = _recovery;
    if (rec == null) return null;
    if (_lockProblem() case final problem?) {
      throw NotebookException(
        recoveryLock?.error == null
            ? 'Noted is already open in another window, which keeps the unsaved edits. Do this there, or close it and try again.'
            : '$problem. Check that Noted can write to it, then try again.',
      );
    }
    final FolderReservations r;
    try {
      r = await rec.transaction((tx) => tx.folderReservations());
    } on RecoveryTimeout {
      throw Notebook._keptEditsRefusal;
    } on FileSystemException {
      throw Notebook._keptEditsRefusal;
    }
    if (r.newer != null) {
      throw const NotebookException('Some kept edits are from a newer version of Noted. Update Noted, then try again.');
    }
    if (r.unresolved case final file?) {
      throw NotebookException(
        isMobilePlatform // its files are out of the user's reach there
            ? "Noted can't tell which folder some kept edits are for. Restart Noted, then try again."
            : "Noted can't tell which folder the kept edits in $file are for. Move that file to another folder to keep it, then try again.",
      );
    }
    if (r.unknown) throw Notebook._keptEditsRefusal;
    return r;
  }

  // Waits until no other new folder is between reading what recovery reserves and
  // its binder file (the reading itself is a recovery transaction, and would make
  // the other's stale). The returned call ends the turn.
  Future<void Function()> _namingTurn() async {
    final before = _naming;
    final mine = Completer<void>();
    _naming = mine.future;
    await before;
    return () {
      if (!mine.isCompleted) mine.complete();
    };
  }

  /// Runs [body], which names and fills a new folder, while no other one is named.
  Future<T> inNamingTurn<T>(Future<T> Function() body) async {
    final end = await _namingTurn();
    try {
      return await body();
    } finally {
      end();
    }
  }

  // Whether [r] still says what the recovery files reserve: the lock is held
  // and nothing in the recovery folder changed since it was taken.
  bool _reservationsHold(FolderReservations r) {
    final l = recoveryLock;
    return !_disposed && (l == null || l.check()) && r.stillHolds();
  }

  /// The free names in the folder [parent]. Throws a [NotebookException] when
  /// what is kept, or what is in [parent], can't be told now.
  Future<FolderNames> folderNamesIn(String parent) async {
    parent = _normalizePath(parent);
    final kept = await _reservationsForNames();
    final there = <String>{};
    try {
      await for (final e in (folderSeams.list ?? (Directory d) => d.list(followLinks: false))(Directory(parent))) {
        final name = _folderName(e.path);
        there
          ..add(name.toLowerCase())
          ..add((stubTargetName(name) ?? name).toLowerCase());
      }
    } on FileSystemException catch (e) {
      debugPrint('Listing $parent for a new folder failed: ${e.message}');
      throw const NotebookException("Noted can't read the folder it would be in. Try again.");
    }
    return FolderNames._(this, parent, kept, there);
  }

  // The room for a folder's name in [parent] that keeps [inside] (the longest
  // path in it) under 260 characters, on Windows; null elsewhere.
  int? _nameRoom(String parent, int inside) =>
      Platform.isWindows || folderSeams.budgetAnywhere ? 259 - parent.length - 1 - (inside > 0 ? inside + 1 : 0) : null;

  // Makes a new, empty subfolder of the default binder folder named after
  // [name] ("Name", else "Name 2" … "Name 999") and returns the claim on it,
  // which the caller lets go. [inside] is the longest path that will be written
  // in it.
  //
  // The built-in default folder is made if it is missing; one the user chose
  // never is.
  Future<FolderClaim> _newBinderFolder(String name, {required int inside}) async {
    final end = await _namingTurn();
    try {
      return (await _makeBinderFolder(name, inside)).._endTurn = end;
    } on FileSystemException catch (e) {
      end();
      throw _creationFailed(e);
    } on Object {
      end();
      rethrow;
    }
  }

  Future<FolderClaim> _makeBinderFolder(String name, int inside) async {
    final root = defaultBinderFolderPath;
    if (_pullOnly(root)) throw NotebookException(pullOnlyMessageFor(root));
    _assertTested(root);
    final builtin = settings?.defaultBinderFolder == null || Notebook._key(root) == Notebook._key(builtinBinderFolderPath);
    if (builtin) {
      await createFolderCoordinated(Directory(root));
    } else if (!await Directory(root).exists()) {
      throw const NotebookException('The default binder folder was not found. Choose another one in Settings.');
    }
    final names = await folderNamesIn(root);
    final room = _nameRoom(root, inside);
    for (var n = 1; n <= 999; n++) {
      final fit =
          binderFolderNameForTitle(name, number: n, maxUnits: room) ??
          binderFolderNameForTitle('New binder', number: n, maxUnits: room);
      if (fit == null) {
        throw const NotebookException('Could not create the binder: the folder path is too long. Choose a shorter folder.');
      }
      final claim = names.claim(fit);
      if (claim == null) continue;
      try {
        await folderSeams.beforeCreate?.call(claim.path);
        final r = await createFolderExclusiveMade(claim.path, stillAllowed: claim.valid);
        if (r.outcome == CreateOutcome.exists) {
          claim.release(); // taken since the listing: the next number
          continue;
        }
        if (r.outcome == CreateOutcome.busy) {
          throw claim.problem() ?? const NotebookException('Could not create the binder: the folder is busy. Try again.');
        }
        claim.made = r.folder;
        // A bookmark of its own, on record before binders.json lists the binder (R5.3).
        await icloud?.bookmarkCreated(claim.path);
        return claim;
      } on Object {
        await _removeNewFolder(claim);
        claim.release();
        rethrow;
      }
    }
    throw const NotebookException('Could not create the binder: every name for its folder is taken.');
  }

  // Removes the folder [claim]'s caller made, only while it is that folder and
  // empty. Never throws.
  Future<void> _removeNewFolder(FolderClaim claim) async {
    final made = claim.made;
    if (made == null) return;
    bool mayTouch() => _mayTouch(claim.path);
    try {
      made.hasIdentity
          ? await removeMadeFolderIfIntact(made, stillAllowed: mayTouch)
          : await removeEmptyFolder(made.path, stillAllowed: mayTouch);
    } on StorageBusy catch (e) {
      debugPrint('The folder is busy; not removing the empty binder folder: ${e.message}');
    } on FileSystemException catch (e) {
      debugPrint('Removing the empty binder folder failed: ${e.message}');
    }
  }

  static NotebookException _folderChanged(String path) =>
      NotebookException("The new binder's folder changed before it was filled; it is left in $path.");

  // Publishes [binder] as the first file in the folder [claim]'s caller made,
  // which must still be that folder and empty: checked in the turn, and again
  // right before the OS call. A file that is there first is never adopted.
  Future<void> _publishFirst(FolderClaim claim, Binder binder, {CoordinationCheck? expect}) async {
    final made = claim.made!;
    final dir = Directory(claim.path);
    final store = _binderStore(dir);
    final identity = _identityOf(binder.write);
    await _lockRunUngated(dir, () async {
      final BinderCreated created;
      var refused = false;
      bool may(Set<String> allow) => claim.valid() && madeFolderIntact(made, allow: allow);
      if (!may(const {})) throw claim.problem() ?? _folderChanged(claim.path);
      try {
        created = await store.create(
          binder,
          expect: expect,
          createFolder: false,
          stillAllowed: (tmp) => !(refused = !may({tmp.path})),
        );
      } on FileSystemException {
        if (!refused) rethrow;
        throw claim.problem() ?? _folderChanged(claim.path);
      }
      if (created != BinderCreated.created) throw _folderChanged(claim.path);
      _emitPublished(store.file.path, identity, binder.write);
      claim._filled();
    });
  }

  // Publishes [binder] in the folder the user picked for a template (C): never
  // over a binder file, nor beside a complete copy of one.
  Future<void> _publishBinderFile(FolderClaim claim, Binder binder, {CoordinationCheck? expect}) async {
    final dir = Directory(claim.path);
    final store = _binderStore(dir);
    final identity = _identityOf(binder.write);
    final created = await _lockRunUngated(dir, () async {
      if (!await store.file.exists()) {
        final sw = await store.sweepLeftovers(restore: false);
        if (sw.copies.any((c) => c.isTemp && c.binder != null)) return null;
      }
      var refused = false;
      try {
        final r = await store.create(
          binder,
          expect: expect,
          createFolder: false,
          stillAllowed: (_) => !(refused = !claim.valid()),
        );
        if (r == BinderCreated.created) {
          _emitPublished(store.file.path, identity, binder.write);
          claim._filled();
        }
        return r;
      } on FileSystemException {
        if (!refused) rethrow;
        throw claim.problem() ?? NotebookFolders._folderChanged(claim.path);
      }
    });
    if (created == null) {
      throw const NotebookException(
        'That folder holds a copy of a binder file from an interrupted change. '
        'Open the folder as a binder to put it back first.',
      );
    }
    if (created == BinderCreated.exists) {
      throw const NotebookException(
        'That folder already has a binder. Choose an empty folder for the new binder.',
      );
    }
  }

  // Whether the file at [path] holds exactly [bytes] now. One that can't be
  // read, or isn't downloaded, does not. Synchronous.
  bool _sameBytesNow(String path, List<int> bytes) {
    try {
      final r = readStoredSync(path);
      return r is StoredBytes && listEquals(r.bytes, bytes);
    } on Object {
      return false;
    }
  }

  // Whether a page file in [dir] may hold page [id] under whatever name (a sync
  // rename, a conflict copy): its own id counts, not a subpage's `parent`. One
  // that can't be read, or isn't a page now but names the id, counts, as does a folder
  // that can't be listed. Synchronous: asked right before an unlink.
  bool _pageMayBeIn(Directory dir, String id) {
    try {
      for (final f in dir.listSync(followLinks: false)) {
        if (!_folderName(f.path).contains(PageStore.extension)) continue;
        if (f is! File) return true;
        final r = readStoredSync(f.path);
        if (stubTargetName(_folderName(f.path)) != null || r is! StoredBytes) return true;
        final text = utf8.decode(r.bytes, allowMalformed: true);
        if (!text.contains(id)) continue;
        try {
          if (readPage(text).id == id) return true;
        } on PageFormatException {
          return true;
        }
      }
      return false;
    } on Object {
      return true;
    }
  }

  // New binder: the folder, its first file, the listing.
  Future<BinderSection> _createBinder(String name) async {
    final claim = await _newBinderFolder(name, inside: binderFileName.length);
    String? left; // the folder, once its binder file is there
    try {
      await _binderSeam('made', claim.path);
      final fresh = Binder.create(
        title: _folderName(claim.path),
        color: binderPalette[_binders.length % binderPalette.length],
      );
      await _publishFirst(claim, fresh);
      left = claim.path;
      return (await _listClaimed(claim, made: fresh.id)).section;
    } on FileSystemException catch (e) {
      throw _creationFailed(e, left: left);
    } finally {
      if (left == null) await _removeNewFolder(claim);
      claim.release();
    }
  }

  static NotebookException _creationFailed(FileSystemException e, {String? left}) {
    final where = left == null ? '' : ' It is left in $left.';
    return NotebookException(
      e is StorageBusy
          ? 'Could not create the binder: the folder is busy.$where Try again.'
          : 'Could not create the binder: ${e.message}${where.isEmpty ? '' : '.$where'}',
    );
  }

  // The longest path a binder made from [template] writes in its folder: the
  // binder file, a page's file, or a file of a page's attachments.
  int _longestIn(NotedTemplate template) {
    final id = 'x' * newId().length;
    var longest = max(binderFileName.length, '$id${PageStore.extension}'.length);
    final templates = appTemplatesDirectory;
    if (templates == null) return longest;
    final assets = assetsFolderName(id).length;
    for (final p in template.pages) {
      final src = Notebook._safeTemplateAssets(templates, template.id, p.id);
      if (src == null || !src.existsSync()) continue;
      try {
        for (final e in src.listSync(recursive: true, followLinks: false)) {
          longest = max(longest, assets + e.path.length - src.path.length);
        }
      } on FileSystemException {
        // What can't be listed can't be measured: the name keeps its limit.
      }
    }
    return longest;
  }

  // Lists the folder of [claim] as a binder. With [made] (the id of the binder
  // this notebook put in it) it is listed only while it holds that binder, and
  // nothing in it is made or swept. Without [create], a folder with no binder
  // file is refused instead of given one.
  Future<({BinderSection section, bool added, bool wasRemoved})> _listClaimed(
    FolderClaim claim, {
    String? made,
    bool create = true,
  }) async {
    await flush();
    final r = await _queued(() => _listBinder(claim.path, found: false, made: made, making: create ? claim : null));
    if (r == null) throw const NotebookException('Noted is closing.');
    final refused = r.refused;
    if (refused != null) throw NotebookException(refused);
    return (section: r.section!, added: r.added, wasRemoved: r.wasRemoved);
  }

  /// Lists the folder of [claim], which its caller just filled with the binder
  /// [binderId]: only while it holds that binder, and nothing in it is made or
  /// swept.
  Future<({BinderSection section, bool added, bool wasRemoved})> addClaimed(FolderClaim claim, {required String binderId}) {
    claim._filled();
    return _listClaimed(claim, made: binderId);
  }

  /// Takes the folder [path] for a sync pull that is about to make it, or null
  /// when the name is taken. Until the folder is there the claim is good only
  /// while recovery keeps nothing new; after that, while no edit is kept for it.
  /// Pull-only folders are the pull's to write.
  Future<({bool Function() valid, void Function() release})?> claimFolderForPull(String path) async {
    // Not a wait for the creation that holds it.
    if (_claimed(path)) return null;
    final claim = await inNamingTurn(
      () async => _claimFolder(path, _FolderUse.name, kept: await _reservationsForNames()),
    );
    if (claim == null) return null;
    bool valid() {
      if (!claim._held || _disposed || !_mayTouch(claim.path)) return false;
      if (!Directory(claim.path).existsSync()) {
        final kept = claim._kept;
        return kept == null || _reservationsHold(kept);
      }
      return !_editKeptFor(claim.path);
    }

    return (valid: valid, release: claim.release);
  }

  // The binder id recorded for [folder] now, captured when a job is queued.
  String? _recordedAt(Directory folder) => _binderIds.isEmpty ? null : _binderIds[Notebook._key(_normalizePath(folder.path))];

  // Runs [job] in its turn at [folder], unless the folder is no longer the one
  // the job was queued for ([queuedFor] is the binder id recorded then):
  //
  // - the binder left it (a rename): nothing may make the old folder again;
  // - another binder is listed there now;
  // - its binder is not listed any more (Remove binder is not queued) and the
  //   file there isn't that binder's: a last save of a removed binder still
  //   lands in its own folder.
  //
  // Asked when the turn starts, never when the job is queued. A refusal is for
  // now only: a save stays pending or kept, as for a held binder.
  Future<T> _inTurn<T>(Directory folder, String? queuedFor, Future<T> Function() job) {
    final key = Notebook._key(_normalizePath(folder.path));
    if (!_leftFolders.containsKey(key) && (queuedFor == null || _binderIds[key] == queuedFor)) return job();
    return _afterTurnCheck(folder, key, queuedFor, job);
  }

  Future<T> _afterTurnCheck<T>(Directory folder, String key, String? queuedFor, Future<T> Function() job) async {
    final now = _binderIds[key];
    if (queuedFor != null && now != null && now != queuedFor) throw const _BinderUnreadableNow();
    final want = _leftFolders[key] ?? queuedFor;
    if (want != null && await _idOnDisk(folder) != want) throw const _BinderUnreadableNow();
    // The same binder is back in a folder it left.
    _leftFolders.remove(key);
    return job();
  }

  // The id of the binder file in [folder], or null when there is none that can
  // be read now.
  Future<String?> _idOnDisk(Directory folder) async {
    final text = (await _readBinderText(_binderStore(folder).file)).text;
    if (text == null) return null;
    try {
      return Binder.parse(text).id;
    } on BinderFormatException {
      return null;
    }
  }

  /// Runs [job] as a folder job at [path], as a page save does ([gate]) or a
  /// binder-file job.
  @visibleForTesting
  Future<T> lockRunForTest<T>(String path, Future<T> Function() job, {bool gate = true}) =>
      _lockRun(Directory(path), job, gate: gate);

  /// Marks [path] as left by binder [id], as a rename does.
  @visibleForTesting
  void leaveFolderForTest(String path, String id) => _leftFolders[Notebook._key(_normalizePath(path))] = id;

  /// Records [id] for [path], as listing a binder there does.
  @visibleForTesting
  void recordBinderIdForTest(String path, String id) => _binderIds[Notebook._key(_normalizePath(path))] = id;
}
