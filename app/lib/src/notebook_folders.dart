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

  /// The creation's one check, from making the folder to removing it (t2c). Null for a folder that was there.
  CoordinationCheck? check;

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
  ///
  /// [forId] is the binder the name is for: a folder that binder left itself is free.
  FolderClaim? claim(String name, {String? forId}) {
    if (_there.contains(name.toLowerCase())) return null;
    return _notebook._claimFolder('$_parent${Platform.pathSeparator}$name', _FolderUse.name, kept: _kept, forId: forId);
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
  // [forPull]: see [_nameKept].
  FolderClaim? _claimFolder(String path, _FolderUse use, {FolderReservations? kept, String? forId, bool forPull = false}) {
    path = _normalizePath(path);
    final key = _claimKey(path);
    if (_claims.containsKey(key)) return null;
    if (use == _FolderUse.name) {
      if (_nameKept(path, kept, forId, forPull)) return null;
    } else {
      // A folder that is there again is taken for what it holds now.
      if (Directory(path).existsSync()) _leftFolders.remove(Notebook._key(path));
    }
    return _claims[key] = FolderClaim._(this, path, key, use, kept);
  }

  // Whether a new folder may not be named [path], whatever is on disk: a listed
  // or default folder is there or inside it (its disk may be away), a binder
  // left it in this session, or recovery keeps an edit for it. [forPull]: a sync pull may
  // take the name of its own binders whose folder is gone.
  bool _nameKept(String path, FolderReservations? kept, [String? forId, bool forPull = false]) {
    bool at(String? p) => p != null && FolderReservations.within(_normalizePath(p), path);
    return _binders.values.any((b) => at(b.path) && !(forPull && _goneFromPull(b, path))) ||
        _folders.keys.any(at) ||
        at(defaultFolderPath) ||
        at(defaultBinderFolderPath) ||
        at(settings?.defaultPageFolder) ||
        (_leftFolders[Notebook._key(path)] ?? forId) != forId ||
        (kept?.reserves(path) ?? false) ||
        _editKeptFor(path);
  }

  // Whether the binder [b], at or under [path], is one a pull made there and whose folder is gone.
  bool _goneFromPull(BinderSection b, String path) =>
      b.missing && _pullOnly(b.path) && _readOnlyRootOf(b.path) == _readOnlyRootOf(path);

  // Whether recovery holds an edit for a folder at or under [path], as last listed.
  bool _editKeptFor(String path) => _recovery?.indexEntries.any((e) => FolderReservations.within(e.folder, path)) ?? false;

  // As [_editKeptFor], but for more than kept copies ([Notebook._isKeptCopy]): those
  // hold no edit, and go along when the folder gets another name ([_carryCopies]).
  // With [kept] also for a file there that is not known as such a copy.
  bool _editHolds(String path, [FolderReservations? kept]) {
    final there = [
      for (final e in _recovery?.indexEntries ?? const <RecoveryEntry>[])
        if (FolderReservations.within(e.folder, path)) e,
    ];
    if (!there.every(Notebook._isKeptCopy)) return true;
    final copies = {for (final e in there) e.file.path};
    return kept?.filesFor(path).any((f) => !copies.contains(f)) ?? false;
  }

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
      assert(guardHolds(!_insideCheckJob, 'a check-queue job waits for a folder that is claimed'));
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

  // Runs [make], which makes a binder in the folder of [claim] that the user picked. It is
  // refused when anything in recovery changed since that was read, also when Noted itself
  // let go of the entry of a page that is saved now: a landed save does that in the
  // background, in more than one step. Then recovery is read again and [make] runs again. An
  // edit kept for the folder, or a file that can't be read, refuses it for good.
  Future<T> _whileKeptHolds<T>(FolderClaim claim, Future<T> Function() make) async {
    for (var again = 3; ; again--) {
      try {
        return await make();
      } on NotebookException catch (e) {
        if (again == 0 || !identical(e, Notebook._keptEditsRefusal) || claim._refusal != null) rethrow;
        await _readKeptFor(claim);
      }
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
    // One order everywhere: a turn at naming, then the check queue. The other way round both wait for ever.
    assert(guardHolds(_namers == 0 || !_insideCheckJob, 'a check-queue job waits for a turn at naming'));
    final before = _naming;
    final mine = Completer<void>();
    _naming = mine.future;
    _namers++;
    await before;
    return () {
      if (mine.isCompleted) return;
      _namers--;
      mine.complete();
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
    final check = captureCoordinationCheck([root]);
    final builtin = settings?.defaultBinderFolder == null || Notebook._key(root) == Notebook._key(builtinBinderFolderPath);
    if (builtin) {
      await createFolderCoordinated(Directory(root), expect: check);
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
      claim.check = check;
      try {
        await folderSeams.beforeCreate?.call(claim.path);
        final r = await createFolderExclusiveMade(claim.path, stillAllowed: claim.valid, expect: check);
        if (r.outcome == CreateOutcome.exists) {
          claim.release(); // taken since the listing: the next number
          continue;
        }
        if (r.outcome == CreateOutcome.busy) {
          if (!await Directory(root).exists()) throw FileSystemException('The default binder folder is not there any more.', root);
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
    throw NotebookException('Could not create the binder: every name for its folder is taken. Rename or move some of the folders in $root, then try again.');
  }

  // Removes the folder [claim]'s caller made, only while it is that folder and
  // empty. Never throws.
  Future<void> _removeNewFolder(FolderClaim claim) async {
    final made = claim.made;
    if (made == null) return;
    bool mayTouch() => _mayTouch(claim.path);
    try {
      made.hasIdentity
          ? await removeMadeFolderIfIntact(made, stillAllowed: mayTouch, expect: claim.check)
          : await removeEmptyFolder(made.path, stillAllowed: mayTouch, expect: claim.check);
    } on StorageBusy catch (e) {
      debugPrint('The folder is busy; not removing the empty binder folder: ${e.message}');
    } on FileSystemException catch (e) {
      debugPrint('Removing the empty binder folder failed: ${e.message}');
    }
  }

  static NotebookException _folderChanged(String path) =>
      NotebookException("The new binder's folder changed before it was filled; it is left in $path. If there is a binder in it, use Open binder…");

  // A binder file whose publish can't be confirmed is never told as not made.
  static const String _binderUnconfirmed =
      'The binder file may have been created, but another one is in that folder now. Check the folder before trying again.';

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
      } on PublicationUnconfirmed {
        throw const NotebookException(_binderUnconfirmed);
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
      } on PublicationUnconfirmed {
        throw const NotebookException(_binderUnconfirmed);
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
      await _publishFirst(claim, fresh, expect: claim.check);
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
  // file is refused instead of given one. With [expectId] only that binder is
  // listed, as one that discovery found is, and what was set aside in it is put back.
  Future<({BinderSection section, bool added, bool wasRemoved})> _listClaimed(
    FolderClaim claim, {
    String? made,
    bool create = true,
    String? expectId,
  }) async {
    await _flushSaves();
    final r = await _queued(() => _listBinder(claim.path, found: expectId != null, byHand: expectId != null, expectId: expectId, made: made, making: create ? claim : null));
    if (r == null) throw const NotebookException('Noted is closing.');
    final refused = r.refused;
    if (refused != null) throw NotebookException(refused);
    return (section: r.section ?? (throw _changedBinder), added: r.added, wasRemoved: r.wasRemoved);
  }

  static const _changedBinder = NotebookException("The binder in that folder has changed or can't be read now. Try again.");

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
  /// Pull-only folders are the pull's to write. A binder of the same pull that is still
  /// listed there doesn't keep the name once its folder is gone; its row stays, and says so
  /// when another binder is in the folder.
  Future<({bool Function() valid, void Function() release})?> claimFolderForPull(String path) async {
    // Not a wait for the creation that holds it.
    if (_claimed(path)) return null;
    final claim = await inNamingTurn(
      () async => _claimFolder(path, _FolderUse.name, kept: await _reservationsForNames(), forPull: true),
    );
    if (claim == null) return null;
    final rows = [for (final p in _binders.keys) if (FolderReservations.within(_normalizePath(p), claim.path)) p];
    if (rows.isNotEmpty && (hasStub(claim.path) || FileSystemEntity.typeSync(claim.path, followLinks: false) != FileSystemEntityType.notFound)) {
      claim.release();
      return null;
    }
    // What is kept by path is the gone folder's, never the new binder's.
    for (final p in rows) {
      _dropAdoptionsIn(p);
      _pinned.removeWhere((_, file) => Notebook._key(File(file).parent.path) == Notebook._key(p));
      _binderText.remove(Notebook._key(p));
      _inboxForget(p);
    }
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

  // A binder whose folder got another name (0280): listed there, found again ----

  // [path], which is in the folder [from], as it is once that folder is [to];
  // null for one that is somewhere else.
  static String? _movedPath(String path, String from, String to) {
    final full = _normalizePath(path);
    if (!Notebook._key(full).startsWith('${Notebook._key(from)}/')) return null;
    return '$to${full.substring(from.length)}';
  }

  // Lists the binder [section] in the folder [to], which holds it now: away, in the
  // same place of the list, until [_binderBack] reads it. One synchronous step, so
  // no job sees the binder at neither folder or at both. What is kept by folder
  // moves only where the disk can't tell it again: the cover changes that wait
  // (each names its binder), the attachments still owed, and the files chosen for
  // pages in [chosen] (their new paths, by page id). Everything else is read again.
  //
  // False when the binder is no longer listed (Remove binder): then nothing is
  // listed, and its old folder is only marked as left.
  bool _listAt(BinderSection section, String to, String id, {Map<String, String> chosen = const {}}) {
    final from = section.path;
    final fromKey = Notebook._key(from), toKey = Notebook._key(to);
    _leftFolders[fromKey] = id;
    _leftFolders.remove(toKey); // back in a folder it left
    _knownCopies.own(id, to);
    _renameSeq++;
    if (_disposed || !identical(_binders[from], section)) return false;
    bool isIn(String path) => Notebook._key(path).startsWith('$fromKey/');

    for (final files in [_adoptedFiles, _autoPromoted, _pinned]) {
      for (final e in files.entries.toList()) {
        if (!isIn(e.value)) continue;
        final now = chosen[e.key];
        now != null && now == _movedPath(e.value, from, to) ? files[e.key] = now : files.remove(e.key);
      }
    }
    _goneChosen.removeWhere((_, path) => isIn(path));
    _forgetPagesAt(from);

    final away = BinderSection._(to, BinderStatus.unavailable, binder: section.binder, missing: true, reason: section.reason)
      ..saved = section.saved
      ..lastEdited = section.lastEdited
      ..returnTo = section.returnTo
      ..fallbackId = section.fallbackId;
    final entries = _binders.entries.toList();
    _binders.clear();
    for (final e in entries) {
      identical(e.value, section) ? _binders[to] = away : _binders[e.key] = e.value;
    }
    _binderIds
      ..remove(fromKey)
      ..[toKey] = id;
    if (_coverPath == from) _coverPath = to;
    if (_coverTypingPath == from) _coverTypingPath = to;
    if (_coverPending.remove(fromKey) case final waiting?) (_coverPending[toKey] ??= []).addAll(waiting);
    _carryOwed(from, to);
    _movedPages.renamed((path) => Notebook._key(path) == fromKey, to);
    _carriedKept.setAll(0, [for (final c in _carriedKept) c.to == from ? (key: c.key, file: c.file, to: to, id: c.id) : c]);

    _dropLandedIn(from);
    _asidePending.removeWhere((r) => r.loc == from); // they only wait to be deleted: the folder stays
    _pendingCopies.removeWhere(isIn);
    _candidateReads.removeWhere((path, _) => isIn(path));
    _movePublish.removeWhere((key, _) => key.startsWith('$fromKey/'));
    _owedStuck.removeWhere((key, _) => key.startsWith('$fromKey/'));
    _assetsSeen.removeWhere((key, _) => key.startsWith('$fromKey/'));
    _strayWatch.removeWhere((key, _) => key.startsWith('$fromKey/'));
    _binderText.remove(fromKey);
    _ownKeptTemps.remove(fromKey);
    _realKeys.remove(fromKey);
    _rehomeNotes.remove(fromKey);
    _alsoIn = {..._alsoIn}..remove(fromKey);
    _movedTo = {..._movedTo}..remove(fromKey);
    _coverDelay.remove(fromKey);
    _coverHalted.remove(fromKey);
    _coverTimers.remove(fromKey)?.cancel();
    _asideTimers.remove(fromKey)?.cancel();
    for (final key in _debounce.keys.toList()) {
      if (key.startsWith('$fromKey/') || key == 'copies:$fromKey') _debounce.remove(key)?.cancel();
    }
    _trackerForget(from);
    final tidy = _inboxTidies[from];
    _inboxForget(from);
    // The text kept to put back is the binder's: it goes with the folder.
    if (tidy?.kept != null) _inboxTidies[to] = tidy!..signature = null..nextAt = null;
    return true;
  }

  // The attachments a failed Undo still owes to pages of the binder: a set-aside in
  // the folder moved with it, and nothing else looks for one.
  void _carryOwed(String from, String to) {
    for (final d in _assetsOwed) {
      for (final id in d._assetsLeft) {
        final dir = d._assets[id];
        final rec = d._records[id];
        final path = dir == null ? null : _movedPath(dir.path, from, to);
        if (path != null) {
          d._assets[id] = Directory(path);
          if (d._keepTrash.remove(dir!.path)) d._keepTrash.add(path);
        }
        if (rec == null || (path == null && rec.loc != from)) continue;
        d._records[id] = _AsideRecord(
          pageId: rec.pageId,
          title: rec.title,
          loc: rec.loc == from ? to : rec.loc,
          dir: path == null ? rec.dir : Directory(path),
          inPlace: rec.inPlace,
          identities: rec.identities,
        );
      }
    }
  }

  // Whether the binder file [file], which isn't there, is only not downloaded: a
  // stub stands for it. Then it is asked for.
  Future<bool> _binderFileAway(String file) async {
    if (!hasStub(file)) return false;
    await _read(file);
    return true;
  }

  // Looks for every binder whose folder isn't there, once.
  Future<void> _findMissing() async {
    // Asked before the queue: a silent drive holds no check of another folder (0316). The folder check looks again.
    final missing = [for (final b in _binders.values) if (b.missing) b];
    if (missing.isEmpty) return;
    final silent = <BinderSection>{};
    await _inFlight('missing binders question', () => Future.wait([
      for (final b in missing) _folderAnswers(Directory(b.path).parent.path).then((a) => a ? null : silent.add(b)),
    ]));
    try {
      await _queued(() async {
        for (final b in _binders.values.toList()) {
          if (b.missing && !silent.contains(b)) await _findRenamed(b);
        }
      });
    } on Object catch (e) {
      debugPrint('Looking for renamed binder folders failed: $e');
    }
    if (_heldTitles.isNotEmpty) _spawnOutside(() => unawaited(_giveHeldTitles()));
  }

  // Whether something only this session knows is tied to the folder [path]: a
  // delete that isn't settled, a page being opened, moved or put back, a pass over
  // its inbox, or the open page's edits that aren't saved or not even in it. Then the binder's folder
  // stays the one listed. With [pageOpen] the open page and its edits do not count.
  // With [kept] edits that could not be saved do not count once recovery keeps them.
  bool _tiedTo(String path, {bool pageOpen = false, bool kept = false}) {
    bool of(DeletedPages d) => d._location == path || d._locations.containsValue(path);
    final last = _lastDeleted;
    if ((last != null && of(last)) || _held.any(of) || _undoRuns.values.any(of) || _undoing.keys.any(of)) return true;
    if (_openingLoc == path || _retryingOwed || _leaving > 0 || (_inboxTidies[path]?.running ?? false)) return true;
    if (_loc.entries.any((e) => e.value == path && (_isBusy(e.key) || _deleting.containsKey(e.key)))) return true;
    if (pageOpen) return false;
    final open = _openIn(path);
    return open != null &&
        (_draftIn(path) || _preview != null || _pendingSave != null || (_saveTimer?.isActive ?? false) || (_trouble.isTrouble && _trouble.pageId == open && !(kept && _trouble.kind == TroubleKind.failing && _openKept(path))));
  }

  // Whether the open page, one of the folder [path], has text that would be lost with it:
  // typed in an editor that has not given it to the page (a cell of a flow box, the page's
  // title), or in the page but neither in what was last read or saved ([_base]) nor kept.
  bool _draftIn(String path) {
    final open = _openIn(path);
    if (open == null) return false;
    final c = _current!, b = _base;
    return c.hasOpenEditorCommits ||
        (_titleTypingPage == open && (_titleTyping?.call() ?? false)) ||
        (!identical(b, c.page) && (b == null || _baseWritten(b) != writePage(c.page)) && !_openKept(path));
  }

  // Whether recovery keeps the open page, one of the folder [path], as it is now.
  bool _openKept(String path) {
    final text = writePage(_current!.page);
    return _keptIn(Notebook._key(path)).any((e) => e.pageId == _current!.page.id && !_ofAnother(e) && e.pageText == text);
  }

  // A missing binder waits for the draft on its open page: looked for again when
  // the draft is gone or the page is left ([pageDraftChanged]).
  void _waitForDraft() {
    if (_draftHolds) return;
    _draftHolds = true;
    _current?.addListener(pageDraftChanged);
  }

  /// An editor's draft may have ended (see [_waitForDraft]).
  void pageDraftChanged() {
    if (!_draftHolds || _disposed || _binders.values.any((b) => b.missing && _draftIn(b.path))) return;
    _draftHolds = false;
    _current?.removeListener(pageDraftChanged);
    _spawnOutside(() => unawaited(_findMissing()));
  }

  /// The title field of page [page] says with [typing] whether it holds text that
  /// is not the page's title yet.
  /// [take] commits it as leaving the field does (see [_takeTitleTyping]). [put] sets it
  /// before the first wait and leaves the field open, and is false when the page didn't
  /// take it (see [commitTyped]).
  void registerTitleTyping(String page, bool Function() typing, Future<void> Function() take, {bool Function()? put}) {
    _titleTypingPage = page;
    _titleTyping = typing;
    _titleTake = take;
    _titlePut = put;
  }

  void unregisterTitleTyping(bool Function() typing) {
    if (_titleTyping != typing) return;
    _titleTypingPage = null;
    _titleTyping = null;
    _titleTake = null;
    _titlePut = null;
  }

  // Takes what the title field has typed and not sent, which it sends only when it is left.
  Future<void> _takeTitleTyping() async => (_titleTyping?.call() ?? false) ? await _titleTake?.call() : null;

  // Asks before the titles kept for the binder or folder [path], with the keys [at], go with it.
  // Null when there are none: the caller then awaits nothing, and it is off the list at once.
  Future<bool>? _askHeldTitles(String path, Set<String> at) {
    final id = currentId;
    final typed = id != null && _locShown(id) == path && (titleFolderGone(id) || isReadOnlyPage(id)) && (_titleTyping?.call() ?? false);
    return !typed && _heldTitles.titlesIn(at).isEmpty ? null : _heldTitles.mayLose(at, typed ? _titleTake : null, (t) => _ask(UserQuestion.removeWithHeldTitles, t));
  }

  /// Keeps [title], typed for the page [page] while it was called [was], when it can't be
  /// given to it because its folder is away, or the page can't be written ([isReadOnlyPage],
  /// as while its binder is held): [_giveHeldTitles] does once it can. False
  /// when neither is so, and nothing is kept. With [awayIn] ([titleAwayIn] while the
  /// title was typed) it is kept either way, and given or dropped by a folder check now: a
  /// binder that was just found has no pages for a moment. Not for a binder that was removed.
  bool holdTitle(String page, String title, String was, {String? awayIn}) {
    final away = titleAwayIn(page);
    final locked = away == null && isReadOnlyPage(page) ? binderKeyOf(_loc[page]!) : null;
    final at = away ?? locked ?? awayIn;
    if (at == null || (away == null && _placeOfKey(at) == null)) return false;
    _heldTitles.hold((at, page), title, was);
    if (away == null && locked == null) _spawnOutside(() => unawaited(checkFolders()));
    return true;
  }

  /// The title kept for [page] (see [holdTitle]), or null.
  String? heldTitleOf(String page) {
    final loc = _locShown(page);
    return loc == null ? null : _heldTitles[(binderKeyOf(loc), page)]?.title;
  }

  /// Whether Esc gives up the title typed for [page]: its folder is away, or one is kept for it.
  bool titleWaits(String page) => titleAwayIn(page) != null || heldTitleOf(page) != null;

  /// The binder or folder of [page] (see [binderKeyOf]) when it is away, so a title can't be
  /// given to the page now, or null.
  String? titleAwayIn(String page) {
    final loc = _locShown(page);
    return loc != null && _titleAway(loc) ? binderKeyOf(loc) : null;
  }

  /// Whether the folder of [page] is away ([titleAwayIn]) or gone from disk and
  /// not noticed yet, as it is while a folder check takes the open drafts.
  bool titleFolderGone(String page) {
    if (titleAwayIn(page) != null) return true;
    final loc = _locShown(page);
    if (loc == null) return false;
    try {
      final dir = _storeOf(loc).directory;
      return !_gate.isSilent(dir.path) && !dir.existsSync(); // silence isn't missing (0316)
    } on NotebookException {
      return true;
    }
  }

  // The listed binder or folder whose key (see [binderKeyOf]) is [key], or null.
  String? _placeOfKey(String key) =>
      [..._binders.keys, ..._folders.keys, _standalone].where((loc) => binderKeyOf(loc) == key).firstOrNull;

  // Where [page] is, also while it is only on screen.
  String? _locShown(String page) => _loc[page] ?? (currentId == page ? _orphanLoc : null);

  bool _titleAway(String? loc) => loc == _standalone ? _defaultGone : (_binders[loc]?.missing ?? _folders[loc]?.missing ?? false);

  /// Forgets the title kept for [page].
  void dropHeldTitle(String page) {
    if (_locShown(page) case final loc?) _heldTitles.drop((binderKeyOf(loc), page));
  }

  /// Saves [title] on this device while it stays in the field of [page], whose folder is
  /// away, and [was], the title it replaces. Null: nothing is typed there any more.
  void keepTitleDraft(String page, String? title, String was) {
    if (_locShown(page) case final loc?) {
      title == null ? _heldTitles.undraft((binderKeyOf(loc), page)) : _heldTitles.draft((binderKeyOf(loc), page), title, was);
    }
  }

  /// [page] has [title] now, typed in its field: one saved by [keepTitleDraft] stays so until the page is.
  void titleTaken(String page, String title) {
    final loc = _locShown(page);
    if (loc == null || !_heldTitles.take((binderKeyOf(loc), page), title, currentId == page ? _current : null)) return;
    _spawnOutside(() => unawaited(_giveHeldTitles()));
  }

  /// The pages of the binder [path] a title waits for, also those that are gone. Memory only.
  Set<String> titlesWaitFor(String path) => _heldTitles.pagesIn(binderKeyOf(path));

  /// The page the file at [path] was read as while its stamp was [stamp], or null. Memory only.
  String? pageReadAs(String path, FileStamp stamp) => _fileStamps[Notebook._key(path)] == stamp ? _pathId[Notebook._key(path)] : null;

  // Gives the titles kept by [holdTitle] to their pages that can be written again, each held until it is saved
  // ([titleSaved]). A page renamed meanwhile keeps its newer title, which is said; one not listed yet waits.
  Future<void> _giveHeldTitles() => _givingTitles = _givingTitles.then((_) => _inFlight('giveHeldTitles', _giveTitlesNow));

  Future<void> _giveTitlesNow() async {
    unawaited(_heldTitles.store()); // again, when that failed
    for (var MapEntry(key: key, value: held) in _heldTitles.entries) {
      final (at, page) = key;
      final loc = _loc[page];
      final open = currentId == page ? _current : null;
      if (open == null && (loc == null || binderKeyOf(loc) != at)) {
        final gone = await _pageGone(at, page);
        if (gone == null || gone == held.gone || _heldTitles[key] != held) continue;
        _heldTitles.setGone(key, gone: gone);
        if (gone) _templateNotice('The title "${held.title}" wasn\'t used: its page "${Notebook._titleOrUntitled(held.was)}" isn\'t in the binder any more. It is used if the page comes back.');
        notifyListeners();
        continue;
      }
      if (_disposed || loc == null || binderKeyOf(loc) != at || _isLocked(loc) || (open?.readOnly ?? false) || _heldTitles[key] != held) continue;
      final now = open?.page.meta.title ?? _metas[page]?.title;
      final renamed = now != held.was && now != held.title && !held.local.contains(now);
      // Nobody would see the notice while Noted closes: it is said at the next start.
      if (now == null || (_exiting && renamed)) continue;
      try { // held until it is written: a write can hang, and exit counts what is held
        if (!renamed && now != (held = _heldTitles.giving(key, held)).title) {
          await rename(page, held.title, from: now, held: true);
          if (open != null) _heldTitles.given[open] = held.title;
        }
        if (open != null && !_trouble.isTrouble) await _flushSaves();
        final kept = _recovery?.entriesFor(_storeOf(loc).directory.path, page).where((e) => !_ofAnother(e) && isKeptEdit(e)) ?? const [];
        if (!await titleSaved(renamed ? now : held.title, kept, () => _afterSaves(() => _loadPage(_storeOf(loc), page))) || _disposed) continue;
      } on _TitleChanged {
        // The newer title is known now: settled as one that was there before.
        if (_disposed) return;
        _rebuildTree();
        unawaited(_giveHeldTitles());
        continue;
      } on Object catch (e) {
        debugPrint('Giving page $page the title typed for it failed: $e');
        continue;
      }
      _heldTitles.settle(key, held, open);
      if (renamed) _templateNotice('The title "${held.title}" wasn\'t used: the page was renamed to "$now" meanwhile.');
      if (_heldTitles[key] != null) unawaited(_giveHeldTitles()); // typed since
      notifyListeners();
    }
  }

  // Whether the binder with the key [at] is back without [page] ([pageGoneFrom]); null: can't be told now.
  Future<bool?> _pageGone(String at, String page) async {
    if (_placeOfKey(at) case final path? when !await _folderAnswers(path)) return null;
    final s = _binders[_placeOfKey(at)];
    if (_disposed || _exiting || s == null || !s.available || s.missing || _isLocked(s.path)) return null;
    return pageGoneFrom(s.path, page, (path) => _pathId[Notebook._key(path)]).then((gone) => _disposed || _exiting ? null : gone);
  }

  // The open page, when it is one of the folder [path], also while that is away.
  String? _openIn(String path) {
    final id = currentId;
    return id != null && (_loc[id] == path || (_loc[id] == null && _orphanLoc == path)) ? id : null;
  }

  // Looks beside the old folder of the missing binder [section] for the one that
  // holds it now, by the binder's id: another device renamed the folder, or this
  // one stopped between the move and the save of the list. Acts only when exactly
  // one folder there has the id and every other could be read; otherwise the
  // binder stays "not found" and the next folder check looks again. Runs in a
  // `_checking` job. Reads only, apart from the list itself. On a [tick] it looks only when
  // something may have changed (see [FindWait]). [chosen] has the folder the user opened
  // ([_openForWaiting]): taken wherever it is, also when it may be a copy.
  Future<void> _findRenamed(BinderSection section, {bool tick = false, FolderClaim? chosen}) async {
    final from = section.path;
    final id = _binderIds[Notebook._key(from)];
    bool free() =>
        !_disposed &&
        !_exiting &&
        _settingsHeld == null &&
        id != null &&
        section.missing &&
        // A file that went before its folder left a hold that nothing lifts once the folder is gone.
        (section._hold == null || (section._hold == BinderHold.missing && !_holdRuns.containsKey(Notebook._key(from)))) &&
        section.pending.isEmpty &&
        !_pullOnly(from) &&
        identical(_binders[from], section) &&
        _binderIds[Notebook._key(from)] == id &&
        !(_keyedOnlyHere(from) && _editKeptFor(from)) && // an edit kept for a folder without its binder file lands only there (0184)
        !_tiedTo(from, kept: true) &&
        !Directory(from).existsSync();
    // A draft on its open page, there already or begun during the look: looked for again after it.
    bool may() {
      if (!_disposed && section.missing && _draftIn(from)) _waitForDraft();
      return free();
    }

    if (!may()) {
      section._findWait = null; // looked for as soon as that ends
      return;
    }
    final before = section._findWait;
    if (tick && before != null && !await _findDue(before, from)) return;
    final parentTime = await parentTimeOf(from);
    FindWait wait({String? unsure, FolderReservations? kept}) => FindWait.after(before, now(), folderCheckInterval, parentTime, unsure: unsure, kept: kept);
    final (path: to, :unsure, twin: _) = chosen == null ? await _folderWithId(id!, from) : (path: chosen.path, unsure: null, twin: false);
    bool mayTake(String to) => chosen != null || !_typedWaitsFor(id!, from) || _knownCopies.mayTake(id, to); // as kept edits, never into a copy
    if (to == null || _pullOnly(to) || _nameKeptByList(to) || !mayTake(to)) {
      section._findWait = wait(unsure: unsure);
      return;
    }
    section._findWait = null;
    if (!may()) return;
    final claim = chosen ?? _claimFolder(to, _FolderUse.adding);
    if (claim == null) return;
    try {
      final files = await _chosenAt(from, to);
      if (files == null) return; // one of them can't be read now
      final recovery = await _keptNow();
      if (recovery == null) {
        section._findWait = wait();
        return;
      }
      await _binderSeam('find-kept-read', to);
      var kept = recovery.kept;
      var carried = const <Rekey>[];
      if (kept != null && (kept.reserves(from) || kept.reserves(to))) {
        final both = await _carryKept(kept, from, to, files, byUser: chosen != null);
        if (both == null) {
          section._findWait = wait(kept: _reservationsHold(kept) ? kept : null);
          return;
        }
        (keys: carried, kept: kept) = both;
      }
      final same = await _lockRunUngated(Directory(to), () => _idOnDisk(Directory(to))) == id;
      // From here to the end of [_listAt] nothing is awaited: an edit kept for [to], or
      // for a folder in it, may be another binder's, and would land in this one.
      if (!same || !may() || !mayTake(to) ||(kept != null && !_reservationsHold(kept))) {
        await _settleRekeys(carried, const {});
        return;
      }
      final open = _openIn(from);
      final places = _placesIn(from);
      // Ended below, however this goes.
      _relisting = FolderRename(from, to, {
        for (final e in _loc.entries)
          if (e.value == from) e.key,
      });
      // The open page stays on screen, with its selection, caret and undo. A
      // preview or a blocked file is opened again below.
      final shown = open != null && _preview == null && _diskBlockId == null ? _current : null;
      if (open != null && shown == null) _disposeCurrent(); // it has no edits but kept ones
      // What the session kept has its new entries now: its next save retires those.
      if (_session case final s? when shown != null) {
        for (final k in carried) {
          if (s.own.remove(k.old.key) case final seq?) s.own[k.freshGen] = seq;
        }
      }
      _listAt(section, to, id!, chosen: files);
      // Read-only until it is listed in the new folder.
      if (shown != null) _orphanLoc = to;
      _syncReadOnly();
      _rebuildTree();
      _syncWatchers();
      await icloud?.bookmarkCreated(to);
      await _saveSettings();
      if (_recovery case final rec? when carried.isNotEmpty) {
        final files = {for (final e in rec.indexEntries) e.key: e.file.path};
        // Back in the folder it came from: an old entry that is the copy now stays.
        for (final c in [..._carriedKept]) {
          if (carried.any((k) => k.freshGen == c.key.old.key) && _carriedKept.remove(c)) rec.goesFirst.remove(c.file);
        }
        _carriedKept.addAll([for (final k in carried) (key: k, file: files[k.freshGen]!, to: to, id: id)]);
        for (final c in _carriedKept) {
          rec.goesFirst[c.file] = c.key.old;
        }
        await _settleCarried(rec);
      }
      await _binderBack(to);
      _holdPlaces(places, to);
      _cloudReleased(from);
      _endRelisting(); // it is listed: what waited may go, and the open below must not wait for itself
      if (shown == null) {
        if (open != null) await _openAgainAt(open, to);
      } else if (identical(_current, shown)) {
        if (_loc[open] != to && !(_binders[to]?.missing ?? false)) {
          // The folder doesn't list it after all: as if it had been closed.
          _disposeCurrent();
          await _openAgainAt(open!, to);
        }
      }
    } finally {
      _endRelisting();
      claim.release();
    }
    if (!_disposed) notifyListeners();
  }

  // The user opened the folder of [claim], of a listed binder whose own folder isn't there, and
  // something waits for it: that choice says what Noted can't tell, so after asking the binder is
  // listed there with what waits. Null when it is no such folder.
  Future<BinderSection?> _openForWaiting(FolderClaim claim, String? expectId) async {
    final to = claim.path;
    final id = (await _readCandidate('$to${Platform.pathSeparator}$binderFileName')).id;
    final s = id == null || (expectId ?? id) != id ? null : _binderWithId(id);
    if (s == null || !s.missing || !(_editKeptFor(s.path) || _typedWaitsFor(id!, s.path))) return null;
    if (!await _ask(UserQuestion.openWhereChangesWait, waitingFor(s.title, heldPagesFor(s.path)))) throw const LeaveCancelled();
    await _queued(() => _findRenamed(s, chosen: claim));
    if (_heldTitles.isNotEmpty) _spawnOutside(() => unawaited(_giveHeldTitles()));
    return _binderIds[Notebook._key(to)] == id && _binders[to] != null ? _binders[to] : throw NotebookException(notOpenedFor(s.title));
  }

  // Whether a title or a cover change waits for the binder [id] listed in [path].
  bool _typedWaitsFor(String id, String path) => _heldTitles.anyIn(id) || (_coverPending[Notebook._key(path)]?.isNotEmpty ?? false);

  // The ids of the listed binders that something waits for: `binders.json` keeps what tells their folders from copies.
  Set<String> _waitedFor() => {
    for (final b in _binders.values)
      if (_binderIds[Notebook._key(b.path)] case final id? when _editKeptFor(b.path) || _typedWaitsFor(id, b.path)) id,
  };

  // Saves that when it isn't on disk as it is now: something waits, or nothing does any more, or a copy was seen.
  Future<void> _saveKnownCopies() async {
    if (_disposed || _settingsHeld != null || bindersFile == null) return;
    if (_knownCopies.due(_knownCopies.records(_waitedFor()), now())) await _saveSettings();
  }

  // Whether [x] and [y] keep the same edit, whatever folder each is for.
  static bool _sameEdit(RecoveryEntry x, RecoveryEntry y) =>
      x.pageId == y.pageId && x.pageText == y.pageText && x.baseText == y.baseText && x.ai == y.ai;

  // Writes what recovery keeps for the folder [from] again for [to], where the binder is
  // now, as a move does with a page's entries (0277): each new entry is read back, and the old
  // one goes only once the binder is listed in [to] ([_settleRekeys]). Only when all of it is
  // for pages whose files are in [to] ([chosen]: the files chosen for some), and nothing is kept
  // for [to] but the exact copies that a try which was stopped left: those are made again.
  // Null when it waits; then nothing new stays for [to]. The caller checks the returned
  // reservations in the step that lists the binder.
  Future<({List<Rekey> keys, FolderReservations kept})?> _carryKept(
    FolderReservations kept,
    String from,
    String to,
    Map<String, String> chosen, {
    required bool byUser,
  }) async {
    final rec = _recovery;
    if (rec == null || _namers > 0 || reservationKey(from) == reservationKey(to)) return null;
    // A copy that was beside the folder while that was there: the folder may come back. Not asked
    // when the user opened it ([byUser]).
    final id = _binderIds[Notebook._key(from)];
    if (id == null || (!byUser && _knownCopies.mayBeCopy(id, to))) return null;
    List<RecoveryEntry> of(String folder) => [
      for (final e in rec.indexEntries)
        if (FolderReservations.within(e.folder, folder)) e,
    ];
    // Exactly the files of [entries] are kept for [folder]: none that couldn't be read as an entry.
    bool only(FolderReservations r, String folder, List<RecoveryEntry> entries) =>
        setEquals(r.filesFor(folder), {for (final e in entries) e.file.path});

    return inNamingTurn(() async {
      final entries = of(from), copies = of(to);
      if (entries.isEmpty || !_reservationsHold(kept) || !only(kept, from, entries) || !only(kept, to, copies)) return null;
      if (entries.any((e) => Notebook._key(e.folder) != Notebook._key(from) || _superseded.containsKey(e.key) || _unadoptable.contains(e.key))) {
        return null;
      }
      if (entries.any((e) => _otherBinderOf(e) != null) || copies.any((c) => (_keptForId(c) ?? id) != id)) return null; // another binder's, which had the folder before
      if (rec.damagedAiWrites.any((d) => FolderReservations.within(d.folder, from) || FolderReservations.within(d.folder, to))) return null;
      if (copies.any((c) => Notebook._key(c.folder) != Notebook._key(to) || !entries.any((e) => _sameEdit(c, e)))) return null;
      // A stopped try's copies: that session had told the folder from a copy.
      if (!byUser && copies.isEmpty && !_knownCopies.mayFollow(id, to)) return null;
      final pages = {for (final e in entries) e.pageId};
      final there = PageStore(Directory(to));
      for (final page in pages) {
        final read = await _read(chosen[page] ?? there.pathFor(page));
        try {
          if (read is! StoredBytes || readPage(read.pageText).id != page) return null;
        } on Object {
          return null;
        }
      }
      for (final c in Notebook._byTime(copies)) {
        final e = entries.firstWhere((e) => _sameEdit(c, e));
        if (!await rec.transaction((tx) => tx.verify(e))) return null;
        // It may have landed there while the list could not be saved: it is not merged as a new edit then.
        if (c.landed case final m? when !m.done && e.landed == null) {
          if (await rec.transaction((tx) => tx.mark(e, m)) != LandedMarkOutcome.published) return null;
        }
        if (Notebook._isKeptCopy(c)) {
          await rec.transaction((tx) => _dropCopies(rec, tx, {c: e})); // [e] is the same: it stands for it
        } else if (!await _deleteTwin(rec, c, e.key, e.file.path)) {
          return null;
        }
      }
      if (of(to).isNotEmpty || _disposed) return null;
      final List<Rekey> keys;
      try {
        keys = await _rekeyBegin([...pages], PageStore(Directory(from)), there, from, to, copies: true);
      } on NotebookException catch (e) {
        debugPrint('Carrying the edits kept for a renamed binder folder failed: ${e.message}');
        return null;
      }
      await _binderSeam('find-kept-carried', to);
      try {
        final now = await _reservationsForNames();
        final old = of(from);
        if (now != null &&
            _reservationsHold(now) &&
            only(now, from, old) &&
            only(now, to, of(to)) &&
            setEquals({for (final e in old) e.key}, {for (final k in keys) k.old.key}) &&
            setEquals({for (final e in of(to)) e.key}, {for (final k in keys) k.freshGen})) {
          return (keys: keys, kept: now);
        }
      } on NotebookException catch (e) {
        debugPrint('Reading what recovery keeps failed: ${e.message}');
      }
      await _settleRekeys(keys, const {});
      return null;
    });
  }

  // The old entries of [_carryKept] go once the list on disk names the folder the binder is in, or
  // the copy has landed. Before that a stop would leave the list at the old folder with nothing kept for it.
  // One whose copy was replaced goes while the newer entry is there; one whose copy went away
  // from outside is the last with its edits, and stays.
  Future<void> _settleCarried(RecoveryStore rec) async {
    for (final c in [..._carriedKept]) {
      final index = rec.indexEntries;
      final fresh = c.key.freshIn(rec);
      final copy = fresh != null;
      // A copy that a listing only couldn't read is still there.
      if (!copy && File(c.file).existsSync() && !index.any((e) => e.file.path == c.file)) continue;
      final stands = rec.standsNow(c.key.freshGen);
      final standing = index.where((e) => e.key == stands).firstOrNull;
      final gone = standing == null;
      final landed = standing != null && rec.isLanded(standing.name, standing.ai);
      if (copy && !landed && !_listSaved(c.to, c.id)) continue;
      if (_disposed || !_carriedKept.remove(c)) continue;
      if (!copy && !gone && !landed) {
        if (!await _deleteEntry(rec, c.key.old, (path: null, holds: () => rec.holdsNow(stands)))) {
          if (!_disposed) _carriedKept.add(c); // looked at again
          continue;
        }
        rec.goesFirst.remove(c.file);
        continue;
      }
      rec.goesFirst.remove(c.file);
      if (landed) {
        await _deleteEntry(rec, c.key.old);
      } else if (gone) {
        debugPrint('A kept entry of page ${c.key.id} stays: its copy for the new folder is not there any more');
      } else {
        await _settleRekeys([c.key], {c.key.id});
      }
    }
  }

  // The kept copies of the folder [from] name [to], its new name, once the list on disk does. The
  // old ones go when the new ones read back; one that can't be written stays for the old name, and
  // goes when its page has the files. Never throws.
  Future<void> _carryCopies(String from, String to) async {
    final pages = {
      for (final e in _recovery?.indexEntries ?? const <RecoveryEntry>[])
        if (Notebook._key(e.folder) == Notebook._key(from) && Notebook._isKeptCopy(e)) e.pageId,
    };
    if (pages.isEmpty) return;
    try {
      final keys = await _rekeyBegin([...pages], PageStore(Directory(from)), PageStore(Directory(to)), from, to, copies: true);
      await _settleRekeys(keys, pages);
    } on NotebookException catch (e) {
      debugPrint('Carrying the kept copies of a renamed binder folder failed: ${e.message}');
    }
  }

  // Whether the binder list on disk has the binder [id] in the folder [path].
  bool _listSaved(String path, String? id) => bindersFile == null || _savedIds[Notebook._key(path)] == id;

  // Deletes [e], kept for a folder that is neither listed nor there, when the folder its page is
  // listed in keeps an exact copy: a stop between the two halves of [_carryKept] left both, and the
  // edit would hold the old folder's name for ever. True when it is gone. The caller holds the page.
  Future<bool> _dropCarried(RecoveryStore rec, RecoveryEntry e) async {
    try {
      final listed = _loc[e.pageId];
      if (listed == null || _isLocked(listed) || _locOfFolder(e.folder) != null) return false;
      // One that doesn't answer may be there: the next replay looks again.
      if (!await _folderAnswers(e.folder) || Directory(e.folder).existsSync()) return false;
      if (_loc[e.pageId] != listed || _isLocked(listed) || _locOfFolder(e.folder) != null) return false;
      final of = _keptBinders.idOf(e), now = _binderIds[Notebook._key(listed)];
      if (_binders.containsKey(listed) && !_listSaved(listed, now)) return false; // see [_settleCarried]
      if (of != null && of != now) return false; // the other binder's copy is of its own page
      final copies = [
        for (final o in _entriesIn(rec, _normalizePath(_storeOf(listed).directory.path), e.pageId))
          if (_sameEdit(o, e)) o,
      ];
      // A copy marked as landed is only waiting to be deleted: it may be one that was taken back.
      if (copies.isEmpty || copies.any((o) => rec.isLanded(o.name, o.ai) || o.isDone)) return false;
      if (!await rec.transaction((tx) => tx.verify(copies.first)) || _loc[e.pageId] != listed || _locOfFolder(e.folder) != null) return false;
      return await _twoKeys(rec, e, e.folder) ?? false;
    } on Object catch (ex) {
      debugPrint('Deleting a carried recovery entry failed: $ex');
      return false;
    }
  }

  // Opens [page] in the folder [path], where it is now, or another page when that
  // fails; one the user opened meanwhile stays.
  Future<void> _openAgainAt(String page, String path) async {
    if (_disposed || _current != null || _openingId != null) return;
    try {
      if (_loc[page] == path) await _openFresh(page);
    } on _OpenSuperseded {
      return;
    } on Object catch (e) {
      debugPrint('Opening page $page in its renamed folder failed: $e');
    }
    if (_disposed || _current != null || _openingId != null) return;
    try {
      await _openFallback(path);
    } on Object catch (e) {
      debugPrint('Opening a page after its folder was renamed failed: $e');
    }
  }

  // Whether a listed binder, a standalone folder or a default folder is at [path].
  bool _nameKeptByList(String path) {
    final key = Notebook._key(path);
    bool at(String? p) => p != null && Notebook._key(_normalizePath(p)) == key;
    return _binders.keys.any(at) ||
        _folders.keys.any(at) ||
        at(defaultFolderPath) ||
        at(defaultBinderFolderPath) ||
        at(settings?.defaultPageFolder);
  }

  // What recovery keeps, or null when that can't be told now. Not told while a new folder is
  // being named: reading would make what that one read stale, and waiting for it
  // here, inside a queued job, could wait for ever: missing binders are looked for again after it.
  Future<({FolderReservations? kept})?> _keptNow() async {
    if (_namers > 0) {
      final named = _naming;
      _spawnOutside(() => unawaited(named.then((_) => _findMissing())));
      return null;
    }
    try {
      return (kept: await inNamingTurn(_reservationsForNames));
    } on NotebookException {
      return null;
    }
  }

  // Discovery and what recovery keeps (option B of the refused binder) ---------

  /// The binders discovery found and didn't list, because recovery keeps edits for their
  /// folder or a folder in it, or can't be read: an entry names a folder, not a binder, so
  /// listed by itself a binder that just arrived there would take in another one's edits.
  List<KeptEditsHold> get keptEditsHolds => [
    for (final h in _keptHolds.values)
      if (!_binders.keys.any((p) => Notebook._key(p) == Notebook._key(h.path)) && !_removedBinders.contains(h.id))
        KeptEditsHold(h.path, h.title.trim().isEmpty ? _folderName(h.path) : h.title.trim(), NotebookFolders._pagesOf(_editsKeptIn(h.path)), h.why),
  ];

  // The edits kept for the folder [path] and those in it, but for one that is listed on its
  // own: that one's are its own to replay.
  List<RecoveryEntry> _editsKeptIn(String path) => [
    for (final e in _recovery?.indexEntries ?? const <RecoveryEntry>[])
      if (FolderReservations.within(e.folder, path) && _locOfFolder(e.folder) == null) e,
  ];

  static int _pagesOf(List<RecoveryEntry> entries) => {for (final e in entries) (Notebook._key(e.folder), e.pageId)}.length;

  void _setKeptHold(String path, ({String id, String path, String title, String? why})? hold) {
    final key = Notebook._key(path);
    if (_keptHolds[key] == hold) return;
    hold == null ? _keptHolds.remove(key) : _keptHolds[key] = hold;
    if (!_disposed) notifyListeners();
  }

  // Lists the binder [id] that discovery found in [path], unless recovery keeps something for
  // the folder: asked first, and again in the step that lists it. The caller has the folder's
  // claim and runs in the check queue.
  Future<void> _listFound(String id, String path) async {
    String? why;
    for (var n = 0; n < 3; n++) {
      if (_namers > 0) {
        // A new folder is being named, and its caller waits for this queue: never waited for
        // here. The binder is looked at again after it.
        final named = _naming;
        _spawnOutside(() {
          // Not the pass itself: that waits for these jobs.
          final job = named.then((_) {
            unawaited(discoverBinders());
          });
          _discoveryJobs.add(job);
          unawaited(job.whenComplete(() => _discoveryJobs.remove(job)));
        });
        return;
      }
      why = null;
      final FolderReservations? kept;
      try {
        kept = await inNamingTurn(_reservationsForNames);
      } on NotebookException catch (e) {
        why = e.message;
        break;
      }
      if (_disposed) return;
      if (kept?.reserves(path) ?? false) break;
      await _binderSeam('found-kept-read', path);
      var changed = false;
      final r = await _listBinder(
        path,
        found: true,
        expectId: id,
        mayList: () => !(changed = kept != null && !_reservationsHold(kept)),
      );
      if (!changed) {
        if (r.refused != null) debugPrint('Found binder in $path not added: ${r.refused}');
        return _setKeptHold(path, null);
      }
      why = Notebook._keptEditsRefusal.message; // recovery changed meanwhile: asked again
    }
    if (_disposed) return;
    final read = _candidateReads['$path${Platform.pathSeparator}$binderFileName']?.read;
    _setKeptHold(path, (id: id, path: path, title: read?.title ?? '', why: why));
  }

  KeptEditsHold _holdAt(String path) =>
      keptEditsHolds.where((h) => Notebook._key(h.path) == Notebook._key(path)).firstOrNull ??
      (throw const NotebookException('That binder is not there any more.'));

  /// Opens the binder held at [path] (see [keptEditsHolds]) as Open binder… does, which puts
  /// what is kept for the folder back into it: asks first, and opens only that binder.
  Future<void> openHeldBinder(String path) async {
    final hold = _holdAt(path);
    final id = _keptHolds[Notebook._key(path)]!.id;
    if (!await _ask(UserQuestion.openWithKeptEdits, hold.says) || _disposed) return;
    try {
      if ((await _readCandidate('$path${Platform.pathSeparator}$binderFileName')).id != id) throw _changedBinder;
      final section = (await addBinderChecked(path, create: false, expectId: id)).section;
      _setKeptHold(path, null);
      if (section.available) showCover(section.path);
    } on NotebookException {
      _spawnOutside(() => unawaited(discoverBinders())); // the row says what is there now
      rethrow;
    }
  }

  /// Deletes the edits kept for the folder of the binder held at [path], after asking: exactly
  /// those there when it asked. The binder is listed by the look that follows.
  Future<void> discardFolderEdits(String path) async {
    final hold = _holdAt(path);
    final rec = _recovery;
    final entries = _editsKeptIn(path);
    if (rec == null || entries.isEmpty) {
      throw const NotebookException("The edits kept for this folder can't be read now, so they can't be discarded.");
    }
    const busy = NotebookException('Noted is still working on a page of this folder. Try again in a moment.');
    final pages = {for (final e in entries) e.pageId};
    if (pages.any((p) => _isBusy(p))) throw busy;
    final what = entries.any((e) => e.ai != null) ? 'The unsaved edits and AI writes' : 'The unsaved edits';
    if (!await _ask(
      UserQuestion.discardFolderEdits,
      '$what Noted keeps for ${pagesText(_pagesOf(entries))} of ${hold.place}',
    )) {
      return;
    }
    if (_disposed) return;
    if (pages.any((p) => _isBusy(p))) throw busy;
    for (final p in pages) {
      _busy[p] = Notebook._busyDiscarding;
    }
    var left = false;
    final deleted = <RecoveryEntry>[];
    try {
      if (_lockProblem() case final problem?) throw NotebookException("Couldn't discard the kept edits: $problem");
      await rec.transaction((tx) async {
        for (final e in entries) {
          // Listed since the question was asked: they are that binder's now.
          if (_disposed || _locOfFolder(e.folder) != null || !await _deleteExactly(rec, tx, e)) {
            left = true;
          } else {
            deleted.add(e);
          }
        }
      });
    } on NotebookException {
      rethrow;
    } on Object catch (e) {
      throw NotebookException("Couldn't discard the kept edits: ${describeError(e)}", needsAction: true);
    } finally {
      for (final p in pages) {
        _free(p, Notebook._busyDiscarding);
      }
      for (final e in deleted) {
        _forgetAi(e.key);
        _replayProblems.remove(Notebook._entryKey(e));
      }
    }
    if (_disposed) return;
    await _recoverPending(); // the list follows the files as they are now
    if (!_disposed) await discoverBinders();
    if (left) throw const NotebookException("Some of the kept edits have changed or can't be read now, so they were kept.");
  }

  // Whether a folder tick looks for a renamed folder again: the wait [w] is over, or what it
  // rests on has changed.
  Future<bool> _findDue(FindWait w, String from) async {
    final left = w.next.difference(now());
    if (left <= Duration.zero || left > FindWait.longest) return true; // or the clock was set back
    if (await parentTimeOf(from) != w.parentTime) return true;
    if (w.kept case final kept? when !_reservationsHold(kept)) return true;
    final unsure = w.unsure;
    return unsure != null && !(await _readCandidate(unsure)).failed;
  }

  /// Looks at once for the binders whose folder isn't there: the app is back in front.
  void lookForMissingBinders() {
    if (_disposed) return;
    _spawnOutside(() => unawaited(_findMissing()));
  }

  Future<({String? path, String? unsure, bool twin})> _folderWithId(String id, String from) => folderHolding(
    id,
    from,
    cap: _folderCap,
    folders: (parent) async => [
      await for (final e in (folderSeams.list ?? (Directory d) => d.list(followLinks: false))(parent))
        if (e is Directory && !_notABinderFolderName(_folderName(e.path))) _normalizePath(e.path),
    ],
    away: _binderFileAway,
    read: (file) async => switch (await _readCandidate(file)) { final c => (id: c.id, failed: c.failed) },
    same: (a, b) => Notebook._key(a) == Notebook._key(b),
  );

  // The files chosen for pages in the folder [from], as they are in [to] and only
  // while each still holds its page, by page id. Null when one can't be read now.
  Future<Map<String, String>?> _chosenAt(String from, String to) async {
    final out = <String, String>{};
    for (final e in [..._adoptedFiles.entries, ..._pinned.entries]) {
      final path = _movedPath(e.value, from, to);
      if (path == null || out.containsKey(e.key)) continue;
      switch (await _read(path)) {
        case final StoredBytes b:
          try {
            if (readPage(b.pageText).id == e.key) out[e.key] = path;
          } on Object {
            // Not this page now: the choice ends, as it does while the folder is there.
          }
        case StoredMissing():
          break;
        case StoredNotDownloaded() || StoredFailed():
          return null;
      }
    }
    return out;
  }

  // Renaming a binder's folder to its title (0280) ------------------------------

  /// What a view keeps by binder is kept under this key: the binder's id, which
  /// stays when its folder is renamed, or [path] while no id is known.
  String binderKeyOf(String path) {
    final key = Notebook._key(path);
    return _binderIds[key] ?? (_binders.containsKey(path) ? null : _leftFolders[key]) ?? path;
  }

  /// Runs [job], which works in a binder's folder in several steps: no folder is
  /// renamed until it ends.
  Future<T> holdingFolderNames<T>(Future<T> Function() job) async {
    _folderWork++;
    try {
      return await job();
    } finally {
      _folderWork--;
      if (_folderWork == 0) _askRenames();
    }
  }

  // The listed binder with [id].
  BinderSection? _binderWithId(String id) => _binders.values.where((b) => _binderIds[Notebook._key(b.path)] == id).firstOrNull;

  // Where the binder that was in [path] is now, when its folder got another name in
  // this session: a view drawn before that still says [path]. With [id] only when it
  // was that binder.
  String _whereNow(String path, [String? id]) {
    final left = _binders.containsKey(path) ? null : _leftFolders[Notebook._key(_normalizePath(path))];
    return left == null || (id != null && id != left) ? path : _binderWithId(left)?.path ?? path;
  }

  /// The binder a view drew as [b], as it is listed now: its folder may have got
  /// another name since, and another binder may be where it was. Throws a
  /// [NotebookException] when it is not listed any more.
  BinderSection binderNow(BinderSection b) {
    if (identical(_binders[b.path], b)) return b;
    final id = b.binder?.id ?? b.saved?.id;
    final now = id == null || _binderIds[Notebook._key(b.path)] == id ? _binders[b.path] : _binderWithId(id);
    return now ?? (throw const NotebookException('That binder is not available.'));
  }

  // The end of a rename comes at the end of its check-queue job, which waits for the save
  // chain and for folder turns: a job of either never waits for it.
  void _assertMayAwaitRename() {
    assert(guardHolds(!_insideCheckJob && !_chain.insideJob, "a queued job waits for a binder folder's rename"));
  }

  // Until no binder's folder is being renamed. Never awaited in a save-chain or
  // folder job, which the end of the rename may wait for.
  Future<void> _noRename() async {
    while (_renaming != null) {
      _assertMayAwaitRename();
      await _renaming!.done.future;
    }
  }

  // The places held for pages of [path] that were moved while they weren't
  // downloaded (N8): only this session knows them, so they outlive a reading of
  // the folder.
  Map<String, ({String? parentId, int order})> _placesIn(String path) => {
    for (final e in _heldPlacement.entries)
      if (_loc[e.key] == path) e.key: e.value,
  };

  // Holds [places] again, in the binder folder [path], as long as it is listed.
  void _holdPlaces(Map<String, ({String? parentId, int order})> places, String path) {
    if (_disposed || _binders[path] == null) return;
    places.forEach((page, place) {
      if ((_loc[page] ?? path) == path) _heldPlacement.putIfAbsent(page, () => place);
    });
  }

  /// The end of the move or relisting of a binder's folder that runs now, or null.
  /// While it runs that binder's pages are not listed and it can't be written: ask
  /// again after it before calling one gone or refusing a change.
  Future<void>? get folderMoveEnd => _renaming?.done.future ?? _relisting?.done.future;

  // The end of the move or relisting that holds the page [page], or the binder
  // listed in [path]: one of its pages or folders as they were when it began, or
  // one that isn't listed while it runs. Null when nothing holds it. As
  // [_noRename], never awaited in a save-chain or folder job.
  Future<void>? _moveHolding({String? page, String? path}) {
    final key = path == null ? null : Notebook._key(_normalizePath(path));
    for (final m in [?_renaming, ?_relisting]) {
      final holds = page != null
          ? m.pages.contains(page) || (_loc[page] == null && _current?.page.id != page)
          : key == Notebook._key(m.from) || key == Notebook._key(m.to) || !_binders.containsKey(path);
      if (!holds) continue;
      _assertMayAwaitRename();
      return m.done.future;
    }
    return null;
  }

  void _endRelisting() {
    final relisted = _relisting;
    _relisting = null;
    relisted?.done.complete();
  }

  // The end of the rename that is moving the page [page], or the folder [path]; null
  // when there is none to wait for.
  Future<void>? _renameEnd({String? page, String? path}) {
    final r = _renaming;
    if (r == null) return null;
    final key = path == null ? null : Notebook._key(_normalizePath(path));
    if (!r.pages.contains(page) && key != Notebook._key(r.from) && key != Notebook._key(r.to)) return null;
    _assertMayAwaitRename();
    return r.done.future;
  }

  // Whether [folder] has the name for [title], also one that was cut to the room
  // there is for it.
  Future<bool> _folderFits(String folder, String title) async {
    final name = _folderName(folder);
    if (folderNameFits(name, title)) return true;
    if (!folderNameFits(name, title, maxUnits: name.length)) return false;
    final room = await _roomFor(folder);
    return room != null && folderNameFits(name, title, maxUnits: max(room, name.length));
  }

  // The room for another name of [folder], with what is in it now (see [_nameRoom]).
  Future<int?> _roomFor(String folder) async {
    final parent = Directory(folder).parent.path;
    return _nameRoom(parent, _nameRoom(parent, 0) == null ? 0 : await longestPathIn(folder));
  }

  // The title of the binder in [path] was changed here from [was]: its folder follows
  // from now on if it had that title and doesn't have the new one.
  Future<void> _titleChangedFrom(String path, String was) async {
    try {
      final id = _binderIds[Notebook._key(path)], title = _binders[path]?.binder?.title, name = _folderName(path);
      if (id == null || title == null) return;
      final follows = !await _folderFits(path, title) && (_names.follows(id, name, was) || await _folderFits(path, was));
      follows ? _names.fitted(id, name, title) : _names.fits(id);
    } on FileSystemException catch (e) {
      debugPrint('Reading $path for its name failed: ${e.message}');
    }
  }

  // The binder [id] is opened (its cover is shown, or a page of it was left): its folder
  // is asked for again, also after the OS refused it.
  void _binderOpened(String? id) {
    if (id == null) return;
    _names.forgetNote(id);
    _wantRename(id);
  }

  // The folder [from] keeps its name for now: said in Binder settings while its name and
  // [title] are these. Without a title it isn't tried by itself until the binder is opened.
  RenameEnd _keepsName(String id, String from, String? title, String why, {bool again = false, int? waitsFor}) {
    _names.kept(id, _folderName(from), FolderNameNote(why, title: title, waitsFor: waitsFor));
    return (reason: why, again: again);
  }

  // Why the folder of [section] can't be renamed now, or null. Synchronous: also the
  // last thing asked before the OS call. [open]: a page of the binder may still be
  // open (the command leaves it first).
  String? _renameBlocker(BinderSection section, {bool open = false}) {
    final path = section.path;
    final key = Notebook._key(path);
    bool inside(String? p) => p != null && FolderReservations.within(_normalizePath(p), path);
    if (_disposed || _exiting) return 'Noted is closing.';
    if (!_loaded.isCompleted || _settingsHeld != null) return 'Noted is still reading its binder list. Try again.';
    final id = _binderIds[key];
    if (!identical(_binders[path], section) || id == null || !section.available || section.missing) return 'That binder is not available.';
    if (_pullOnly(path)) return pullOnlyMessageFor(path);
    if (section._hold != null || section.other != null) return 'That binder is not available.';
    if (!_mayTouch(path)) return _untestedMessage(path);
    // After a stop between the move and the save, only the id finds it again.
    if (_savedIds[key] != id) return "The binder list isn't saved yet. Try again.";
    if (_editHolds(path)) return KeepsName.keptHere;
    // The command saves what the open page and the cover hold, and asks again.
    final unsaved = open ? _trouble.isTrouble && _openIn(path) == _trouble.pageId : binderHasUnsavedEdits(path, titles: false);
    if (unsaved || section.pending.isNotEmpty || (_coverPending[key]?.isNotEmpty ?? false)) return KeepsName.changesHere;
    if (!open && _coverTypingPath == path) {
      final typed = _coverTyping?.call();
      if (typed != null && typed.text != typed.applied) return KeepsName.changesHere;
    }
    if (_folderWork > 0) return KeepsName.inUse;
    if ((!open && _openIn(path) != null) || _tiedTo(path, pageOpen: open)) return KeepsName.inUse;
    if (_assetsOwed.any((d) => d._assetsLeft.any((p) => d._records[p]?.loc == path || inside(d._assets[p]?.path)))) return KeepsName.inUse;
    if (_adoptedFiles.values.any(inside)) {
      return 'A page of this binder uses a file you chose for it. Start Noted again, then try again.';
    }
    if (_folders.keys.any(inside) || inside(defaultFolderPath) || inside(settings?.defaultPageFolder) || inside(settings?.defaultBinderFolder) || _binders.keys.any((p) => p != path && inside(p))) {
      return 'This folder is, or has in it, another folder Noted uses, so it keeps its name.';
    }
    final access = icloud;
    if (access != null) {
      if (access.hasEntryInside(path)) {
        return 'This folder is, or has in it, another folder Noted uses, so it keeps its name.';
      }
      if (access.statusOf(Directory(path).parent.path) != null) return KeepsName.noAccess;
    }
    if (_gate.isSilent(path)) return KeepsName.noAnswer; // asked again at each folder check
    if (FileSystemEntity.typeSync('$path${Platform.pathSeparator}.git', followLinks: false) != FileSystemEntityType.notFound) return KeepsName.gitHere;
    return null;
  }

  /// Why the folder of the binder in [path] keeps its name, or null when "Rename
  /// folder to match title" can name it now. With `passes` it is worth a try all the
  /// same: what is in the way ends by itself, and nothing says when.
  ({String text, bool passes})? binderFolderRenameReason(String path) {
    final section = _binders[path];
    final binder = section?.binder;
    final why = switch (binder) {
      _ when section == null || binder == null => 'That binder is not available.',
      Binder(:final title) when binderFolderNameForTitle(title) == null => 'The binder has no title.',
      Binder(:final title) when folderNameFits(_folderName(path), title) => KeepsName.hasTitle,
      _ => _renameBlocker(section, open: true),
    };
    if (why != null) return (text: why, passes: why == KeepsName.inUse || why == KeepsName.changesHere || why == KeepsName.noAnswer);
    // Nothing in Noted is in the way: what stopped the last try, if anything did.
    final note = _names.noteOf(_binderIds[Notebook._key(path)]!, _folderName(path), binder!.title);
    return note == null ? null : (text: note.reason, passes: note.passes);
  }

  /// Renames the folder of the binder in [path] to its title, whatever its name is
  /// now. An open page of it is saved and left first, and the cover is shown.
  /// Throws a [NotebookException] with the reason when the name stays.
  Future<void> renameBinderFolderToTitle(String path) async {
    path = _normalizePath(path);
    final id = _binderIds[Notebook._key(path)];
    if (_coverTypingPath == path) _takeCoverTyping();
    await _tryCovers(path);
    await _flushSaves();
    await _folderAnswers(path); // a silent drive is a reason to keep the name
    final section = _binders[path];
    if (section == null || id == null) throw const NotebookException('That binder is not available.');
    if (_renameBlocker(section, open: true) case final why?) throw NotebookException(why);
    if (_openIn(path) != null) {
      if (!await _leaveOpenPage(stayIfUnsafe: true)) throw const NotebookException(KeepsName.changesHere);
      if (_disposed) return;
      if (_openIn(path) != null) _disposeCurrent();
      showCover(path);
    }
    final r = await _renameBinderFolder(id, byUser: true);
    if (r.reason case final why?) throw NotebookException(why);
  }

  // A folder of the binder [id] may be named after the binder's title now: asked when a
  // cover change lands, when the list is read, when a folder is back, and [_binderOpened].
  void _wantRename(String? id) {
    if (id == null || _disposed) return;
    _renameWanted.add(id);
    _askRenames();
  }

  // Tries the renames that wait, each by itself. One that something in Noted holds
  // up keeps waiting: this is asked again when a page is left, when work in the
  // folders ends, and at each folder check. One the OS refused is not: the next open
  // of the binder asks again. A binder still called "New binder" names no folder.
  void _askRenames() {
    if (_renameWanted.isEmpty || _disposed || _exiting || !_loaded.isCompleted || _settingsHeld != null) return;
    for (final id in _renameWanted.toList()) {
      final s = _binderWithId(id);
      final title = s?.binder?.title;
      final name = s == null ? '' : _folderName(s.path);
      if (s == null || title == null || folderNameFits(title, 'New binder') || folderNameFits(name, title) || (_names.noteOf(id, name, title)?.untilOpened ?? false)) {
        _renameWanted.remove(id);
        continue;
      }
      if (_renameBlocker(s) != null || !_renameRuns.add(id)) continue;
      _renameWanted.remove(id);
      _spawnOutside(() => unawaited(_renameWaiting(id)));
    }
  }

  Future<void> _renameWaiting(String id) async {
    var again = false;
    try {
      final s = _binderWithId(id);
      final path = s?.path, title = s?.binder?.title;
      if (path == null || title == null) return;
      // Most folders aren't Noted's to name: found out before anything waits for this.
      if (!await _folderAnswers(path)) {
        again = true;
      } else if (await _folderFits(path, title)) {
        _names.fits(id);
        _names.kept(id,_folderName(path), FolderNameNote(KeepsName.hasTitle, title: title, passes: false));
      } else if (await _names.mayFollow(id, _folderName(path), title, appTemplatesDirectory)) {
        final waitsFor = _names.noteOf(id, _folderName(path), title)?.waitsFor;
        if (waitsFor != null && await parentTimeOf(path) == waitsFor) {
          again = true;
        } else {
          final r = await _renameBinderFolder(id, byUser: false);
          again = r.again;
          if (r.reason case final why?) debugPrint("A binder's folder keeps its name: $why");
        }
      }
    } on Object catch (e) {
      debugPrint("Renaming a binder's folder failed: $e");
    } finally {
      _renameRuns.remove(id);
      if (!_disposed) notifyListeners(); // Binder settings says why
    }
    if (again) _renameWanted.add(id);
  }

  // Names the folder of the binder [id] after its title, unless it is already.
  // Returns why it was not, or null; [again] when only something that passes stood
  // in the way. Without [byUser] only a folder that [BinderNames.mayFollow] is renamed.
  Future<RenameEnd> _renameBinderFolder(String id, {required bool byUser}) async {
    final section = _binderWithId(id);
    final path = section?.path;
    if (path == null) return const (reason: 'That binder is not available.', again: false);
    // The turn at naming comes before the queue, as for a new folder.
    final end = await _namingTurn();
    try {
      return await _queued(() => _renameNow(id, byUser: byUser)) ?? const (reason: 'Noted is closing.', again: false);
    } on NotebookException catch (e) {
      return (reason: e.message, again: true);
    } on FileSystemException catch (e) {
      debugPrint('Renaming the folder $path failed: $e');
      return _keepsName(id, path, section?.binder?.title ?? '', KeepsName.inUse);
    } finally {
      end();
    }
  }

  // One `_checking` job, in the caller's turn at naming.
  Future<RenameEnd> _renameNow(String id, {required bool byUser}) async {
    const done = (reason: null, again: false);
    if (_binderWithId(id)?.path case final path?) await _folderAnswers(path); // a silent drive is a reason below
    final section = _binderWithId(id);
    if (section == null) return const (reason: 'That binder is not available.', again: false);
    if (_renameBlocker(section) case final why?) return (reason: why, again: true);
    final from = section.path;
    final parent = Directory(from).parent.path;
    // The title as it is on disk, not as a section last read it.
    final title = await _lockRunUngated(Directory(from), () => _titleOnDisk(from, id));
    if (title == null) return const (reason: "The binder's file can't be read now. Try again.", again: true);
    if (await _folderFits(from, title)) return done;
    if (!byUser && (folderNameFits(title, 'New binder') || !await _names.mayFollow(id, _folderName(from), title, appTemplatesDirectory))) return done;
    _names.forgetNote(id); // found out again below
    // One that is being renamed on another device, or a copy: which is which isn't known.
    final parentTime = await parentTimeOf(from);
    if ((await _folderWithId(id, from)).twin) return _keepsName(id, from, title, KeepsName.twinHere, again: true, waitsFor: parentTime);
    if (appleMode()) {
      final walk = folderWalk(from);
      if (walk.hasNotDownloaded) {
        for (final p in walk.notDownloaded) {
          askSafely(p, askDownload);
        }
        return _keepsName(id, from, title, "Some files aren't downloaded yet. Try again.");
      }
    }
    final names = await folderNamesIn(parent);
    if (_editHolds(from, names._kept)) return _keepsName(id, from, title, KeepsName.keptHere, again: true);
    final room = await _roomFor(from);
    for (var n = 1; n <= 999; n++) {
      final name = binderFolderNameForTitle(title, number: n, maxUnits: room);
      if (name == null) return _keepsName(id, from, title, 'The folder path would be too long.');
      if (name.toLowerCase() == _folderName(from).toLowerCase()) return done;
      final claim = names.claim(name, forId: id);
      if (claim == null) continue;
      try {
        final r = await _moveFolderOf(section, id, title, claim);
        if (r != null) return r;
      } finally {
        claim.release();
      }
    }
    return _keepsName(id, from, title, 'Every name for it is taken. Change the title, then try again.');
  }

  // Moves the folder of [section] to the one of [claim] and lists it there. Null
  // when the name was taken meanwhile. What the binder is, is asked again right
  // before the move; from the move to the end of [_listAt] nothing is awaited, so
  // no job sees the old folder listed and gone.
  Future<RenameEnd?> _moveFolderOf(BinderSection section, String id, String title, FolderClaim claim) async {
    final from = section.path, to = claim.path;
    if (_renameBlocker(section) case final why?) return (reason: why, again: true);
    final places = _placesIn(from);
    final r = _renaming = FolderRename(from, to, {
      for (final e in _loc.entries)
        if (e.value == from) e.key,
    });
    _renameSeq++;
    var asked = false, moved = false;
    RenameEnd? end;
    try {
      // The watcher holds the folder open, which makes the move fail on Windows.
      await _watchers.remove(from)?.cancel();
      await _binderSeam('rename-claimed', to);
      var listed = false;
      final outcome = await _lockRunUngated(Directory(from), () async {
        if (await _titleOnDisk(from, id) != title) {
          end = const (reason: KeepsName.fileChanged, again: true);
          return MoveOutcome.busy;
        }
        final expect = captureCoordinationCheck([from, to]);
        if (Notebook.forceCopyMoveForTest) return MoveOutcome.cannotRename;
        final o = await moveExclusive(
          from,
          to,
          ask: askDownload,
          expect: expect,
          beforeOsCall: () {
            final why = claim.problem()?.message ?? _renameBlocker(section) ?? KeepsName.changedSince(_readSync('$from${Platform.pathSeparator}$binderFileName'), id, title);
            if (why != null) {
              end = (reason: why, again: true);
              throw StorageBusy(StorageBusyReason.coordination, [from], why);
            }
            asked = true;
          },
        );
        if (o == MoveOutcome.moved) {
          moved = true;
          listed = _listAt(section, to, id);
        }
        return o;
      });
      if (!moved) {
        if (outcome == MoveOutcome.targetExists) return null;
        // Nothing is at the old name: the folder check looks for the binder by its id.
        if (outcome == MoveOutcome.unknown) return _keepsName(id, from, title, KeepsName.mayBeRenamed);
        if (outcome == MoveOutcome.cannotRename) return _keepsName(id, from, null, KeepsName.cantRename);
        return end ?? _keepsName(id, from, title, KeepsName.inUse);
      }
      _names.renamed(id);
      _names.kept(id, _folderName(to), FolderNameNote(KeepsName.hasTitle, title: title, passes: false)); // also a name that was cut
      claim._filled(); // what recovery keeps for a new name no longer matters
      await _binderSeam('rename-moved', to);
      if (listed && !_disposed) {
        await icloud?.bookmarkCreated(to);
        await _binderSeam('rename-bookmarked', to);
        await _saveSettings();
        await _binderSeam('rename-saved', to);
        if (_listSaved(to, id)) await _carryCopies(from, to);
      }
      return const (reason: null, again: false);
    } finally {
      _renameSeq++;
      r.over = true;
      try {
        if (!_disposed && (moved || asked)) {
          await _binderBack(moved ? to : from);
          _holdPlaces(places, moved ? to : from);
        }
        if (moved) _cloudReleased(from);
      } finally {
        if (!_disposed) _syncWatchers();
        _renaming = null;
        r.done.complete();
        if (!_disposed) notifyListeners();
      }
    }
  }

  // The title in the binder file of [folder], or null when it isn't the binder [id]'s
  // or can't be read now. The caller holds the folder's turn.
  Future<String?> _titleOnDisk(String folder, String id) async {
    final b = await _binderOnDisk(Directory(folder));
    return b?.id == id ? b!.title : null;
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
  Future<String?> _idOnDisk(Directory folder) async => (await _binderOnDisk(folder))?.id;

  // The binder file in [folder] as it is now, or null when it can't be read.
  Future<Binder?> _binderOnDisk(Directory folder) async {
    final text = (await _readBinderText(_binderStore(folder).file)).text;
    if (text == null) return null;
    try {
      return Binder.parse(text);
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

  /// The binder id recorded for the listed folder [path].
  @visibleForTesting
  String? binderIdForTest(String path) => _binderIds[Notebook._key(_normalizePath(path))];

  /// The binder id `binders.json` holds on disk for the folder [path].
  @visibleForTesting
  String? savedBinderIdForTest(String path) => _savedIds[Notebook._key(_normalizePath(path))];

  /// How many turns at naming are asked for and not ended.
  @visibleForTesting
  int get namersForTest => _namers;

  /// Whether a binder's folder is being renamed, or about to be.
  @visibleForTesting
  bool get renamingForTest => _renaming != null || _renameRuns.isNotEmpty;
}
