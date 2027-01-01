// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';

import 'package:noted_core/noted_core.dart' show binderFileName, contentHash;
import 'package:noted_mcp/noted_mcp.dart';
import 'package:noted_sync/noted_sync.dart';

import 'binder_folders.dart';
import 'data_folder.dart';
import 'filing.dart';
import 'microsoft.dart';
import 'mirror.dart';
import 'outgoing.dart';
import 'storage.dart';

/// A folder on OneDrive as the setup page shows it. [path] is where it is, from the
/// top of the drive; [above] is the folder it is in, null at the top.
typedef CloudFolder = ({
  String item,
  String path,
  ({String? item})? above,
  bool isBinder,
  bool isAllChecked,
  List<({String item, String name, bool isBinder})> folders,
});

/// Binder folders on the owner's OneDrive, where it writes nothing but inboxes, and
/// those only when the owner switched it on.
///
/// Each folder the owner chose has a copy in the data folder, brought up to date
/// before an answer. An answer comes from the copies of all of them as they were at
/// one moment, or there is none. A filing goes by the inbox on OneDrive, never by
/// its copy.
final class OneDriveStorage implements ConnectorStorage, CopiedFolderSource {
  OneDriveStorage({
    required this._files,
    required this._choices,
    required this._receipts,
    this.isFilingOn = false,
    this._filingFor,
    String? clientId,
    MicrosoftAddresses? addresses,
    LookUp? lookUp,
    Dial? dial,
    Clock? clock,
    this.wait = const Duration(seconds: 180),
    this.setupWait = const Duration(seconds: 10),
    Duration? filingTimeout,
  }) : _clock = StoppableClock(clock) {
    _http = MicrosoftHttp(addresses ?? MicrosoftAddresses(), lookUp: lookUp, dial: dial);
    signIn = MicrosoftSignIn(clientId: clientId, http: _http, files: _files, choices: _choices, clock: _clock, onSignedIn: follow);
    _graph = GraphClient(token: signIn.token, origin: _http.addresses.graph, client: _http, clock: _clock);
    // Without a second try of its own: whoever files decides what comes next.
    _filing = GraphClient(
      token: signIn.token,
      origin: _http.addresses.graph,
      client: _http,
      clock: _clock,
      maxThrottleRetries: 0,
      timeout: filingTimeout ?? const Duration(seconds: 60),
    );
    _copies = Copies(CacheFolder(_files), () => _files.isStopping);
  }

  /// Whether the owner started the server with filing: [filingOption].
  final bool isFilingOn;

  static const String filingOption = '--onedrive-filing';

  // The only account it files for, as [markOf] says it; null when that is any.
  final String? _filingFor;

  /// Gives the account filing is for, beside [filingOption].
  static const String filingAccountOption = '$filingOption-account';

  /// How long an answer waits for OneDrive, and how long a page does.
  final Duration wait;
  final Duration setupWait;

  static const int _tries = 5;

  /// How many folders of one are looked into for a binder, so that a page of many
  /// folders still comes.
  static const int _lookedInto = 50;

  final StoreFiles _files;
  final OneDriveChoices _choices;
  final InboxReceipts _receipts;
  final StoppableClock _clock;
  late final MicrosoftHttp _http;
  late final MicrosoftSignIn signIn;
  late final GraphClient _graph;
  late final GraphClient _filing;
  RemoteFiling? _inboxes;
  late final Copies _copies;

  final Map<String, FolderMirror> _mirrors = {};

  // Orders refreshes and calls, whatever a clock does.
  int _moment = 0;
  Future<void>? _refreshing;
  final Set<Future<void>> _reading = {};
  Future<void> _following = Future.value();
  bool _closed = false;

  @override
  String get kind => 'onedrive';

  bool get _isWorkAccount => _choices.now?.account.isPersonal == false;

  // Whether filing was switched on for another account than the one that is chosen.
  bool get _isOtherAccount => switch (_choices.now) {
    final now? when _filingFor != null => markOf(now.account) != _filingFor,
    _ => false,
  };

  @override
  String? get whyNoFiling => switch (isFilingOn) {
    _ when _isWorkAccount => 'Filing to an inbox isn\'t possible with a work or school account: an AI that tries is told that nothing was filed.',
    false =>
      'Filing to inboxes is switched off: a connection that may read and file only reads, and an AI that tries to file is told that nothing was filed. '
          'Starting the server with $filingOption switches it on.',
    true when _isOtherAccount =>
      'Filing to inboxes is switched on for another Microsoft account than this one: an AI that tries is told that nothing was filed. '
          'It works again when that account is signed in, or when the server is started with filing for this one.',
    true => null,
  };

  @override
  bool get canFile => whyNoFiling == null;

  // As [whyNoFiling], for the AI.
  String? _whyNot() => switch (isFilingOn) {
    _ when _isWorkAccount => 'This server can\'t file with a work or school account. Its owner knows from the setup page.',
    false => 'Filing is switched off on this server.',
    true when _isOtherAccount => 'Filing is switched on for another account than the one this server uses now. Its owner knows from the setup page.',
    true => null,
  };

  @override
  InboxStore inbox(bool Function(InboxRequest request) stillGranted) => _inboxes = RemoteFiling(
    inbox: _inboxOf,
    receipts: _receipts,
    folderOf: _folderOf,
    stillGranted: stillGranted,
    whyNot: _whyNot,
    now: _clock.now,
  );

  // The inbox in the folder [item]. What is refused there counts for the folder of the
  // account that is signed in now, whatever is chosen when the answer comes.
  RemoteInbox _inboxOf(String item) {
    final account = _choices.now!.account, key = keyOf(account, item);
    void refused({bool isSignIn = false}) => switch (_mirrors[key]) {
      final mirror? => mirror.refuse(isSignIn: isSignIn),
      null => _copies.refuse(key),
    };
    return GraphInbox(
      _filing,
      account.drive,
      client: _http,
      onFolderRefused: refused,
      onSignInRefused: () => refused(isSignIn: true),
    );
  }

  @override
  int get refusals => _copies.refusals;

  // The folder a grant is for, while the account is signed in, may be filed to, and it
  // is chosen.
  String? _folderOf(InboxRequest r) {
    final now = _choices.now;
    if (_closed || now == null || !signIn.isSignedIn || _whyNot() != null) return null;
    return now.folders.keys.where((item) => keyOf(now.account, item) == folderNameOf(r.folderId)).firstOrNull;
  }

  /// What a connection is told while there is no sign-in Microsoft takes.
  static const String signedOut = 'This server isn\'t signed in to OneDrive now. Its owner has to sign in on the setup page.';

  /// What it is told while Microsoft refuses one of the chosen folders: from the last
  /// refusal until a listing of that folder, whatever is out of reach in between.
  static const String refused =
      'Microsoft doesn\'t let this server read one of the binders\' folders. Its owner can look at it on OneDrive, or sign in again on the setup page.';

  /// [message], one of these for an AI, as the owner is told it on the pages.
  static String _forOwner(String message) => switch (message) {
    signedOut => 'The server isn\'t signed in to OneDrive now. Sign in to Microsoft to go on.',
    refused => 'Microsoft doesn\'t let the server read one of the chosen folders. Look at it on OneDrive, or sign out of Microsoft and in again.',
    _ => message,
  };

  /// What it is told when no copy is whole.
  static const String incomplete = 'This server\'s copy of the binders isn\'t complete, because OneDrive can\'t be reached now. Try again later.';
  static const String loading = 'This server is still copying the binders from OneDrive. Try again in a few minutes.';
  static const String changing = 'The binders on OneDrive are changing just now. Try again in a moment.';

  /// Takes up the sign-in and the copies there are.
  Future<void> start() async {
    follow();
    await signIn.restore();
  }

  /// Makes what runs here what the owner chose. A folder that isn't chosen any more,
  /// and all of them after a sign-out, are served no more when this returns; their
  /// copies are deleted after it.
  void follow() {
    if (_closed) return;
    final now = _choices.now;
    final wanted = {
      if (now != null && now.isSignedIn)
        for (final f in now.folders.entries) keyOf(now.account, f.key): f,
    };
    final reading = Future.wait(_reading.toList());
    for (final key in {..._mirrors.keys, ..._copies.keys}) {
      if (wanted.containsKey(key)) {
        _copies.end(key, butLast: true);
        continue;
      }
      final stopped = _mirrors.remove(key)?.stop();
      _copies.end(key, unused: Future.wait([reading, ?stopped]));
    }
    for (final MapEntry(:key, value: folder) in wanted.entries) {
      _mirrors[key] ??= FolderMirror(
        item: folder.key,
        key: key,
        label: folder.value,
        driveId: now!.account.drive,
        graph: _graph,
        copies: _copies,
        clock: _clock,
      );
    }
    _following = _following.then((_) => signIn.follow());
  }

  /// Says which account and drive it is without naming them.
  static String markOf(OneDriveAccount a) => contentHash(utf8.encode(jsonEncode([a.account, a.drive, a.isPersonal])));

  /// What stands for the folder [item] of [account] in a grant: the same for no
  /// other folder, drive or account.
  static String keyOf(OneDriveAccount account, String item) =>
      contentHash(utf8.encode(jsonEncode([account.account, account.drive, item])));

  /// Paths in the data folder that are left of old copies, for the owner to look at.
  List<String> get leftFiles => _copies.left.toList()..sort();

  @override
  Future<List<BinderFolder>> read(List<Grant> grants) async => (await readCopy(grants)).folders;

  @override
  Future<({List<BinderFolder> folders, String? warning})> readCopy(List<Grant> grants) async {
    final (:folders, :oldest) = await _held(wait);
    return (folders: servedFolders(grants, folders), warning: oldest == null ? null : warningOf(oldest));
  }

  /// What is said beside an answer from copies that are as old as [listed].
  String warningOf(DateTime listed) {
    final age = _clock.now().difference(listed);
    String count(int n, String what) => '$n $what${n == 1 ? '' : 's'}';
    final text = switch (age) {
      _ when age.inMinutes < 1 => 'less than a minute',
      _ when age.inHours < 1 => count(age.inMinutes, 'minute'),
      _ when age.inDays < 2 => count(age.inHours, 'hour'),
      _ => count(age.inDays, 'day'),
    };
    final at = listed.toUtc().toIso8601String().substring(0, 16).replaceFirst('T', ' ');
    return 'OneDrive can\'t be reached now. This comes from this server\'s copy, made $text ago ($at UTC). '
        'Changes since then aren\'t in it, new restrictions included.';
  }

  @override
  Future<FoundBinders> discover() async {
    try {
      final (:folders, :oldest) = await _held(setupWait);
      final note = oldest == null ? null : 'OneDrive can\'t be reached now, so nothing can be chosen. Try again later.';
      final (:labels, :removed) = _names();
      return foundBinders(folders, settled: oldest == null, note: note, areChosen: true, labels: labels, removedLabels: removed);
    } on StorageUnavailable catch (e) {
      final (:labels, :removed) = _names();
      return FoundBinders(const [], settled: false, note: _forOwner(e.message), areChosen: true, labels: labels, removedLabels: removed);
    }
  }

  // The names of the chosen folders by key, those that are empty or gone too, and of
  // the ones that were. What a copy calls its folder now is kept first.
  ({Map<String, String> labels, Map<String, String> removed}) _names() {
    for (final m in _mirrors.values.toList()) {
      final now = _choices.now, name = m.listedLabel;
      if (_closed || now == null || name == null || keyOf(now.account, m.item) != m.key) continue;
      if (now.folders[m.item] case final had? when had != name) _choices.renamed(m.item, name);
    }
    return switch (_choices.now) {
      final now? => (labels: {for (final f in now.folders.entries) keyOf(now.account, f.key): f.value}, removed: now.removed),
      null => (labels: const {}, removed: const {}),
    };
  }

  // Every chosen folder that is on OneDrive, all as they were at one moment: with
  // no [oldest] one after this call began, or else the last known one, of which the
  // oldest part was seen then. Throws a [StorageUnavailable] when there is none.
  Future<({List<HeldFolder> folders, DateTime? oldest})> _held(Duration limit) async {
    final began = ++_moment, since = Stopwatch()..start();
    var why = changing;
    for (var i = 0; i < _tries; i++) {
      _requireSignIn();
      final inTime = await _refreshed(limit - since.elapsed);
      _requireSignIn();
      final mirrors = _mirrors.values.toList();
      _requireNoRefusal(mirrors);
      final isFresh = mirrors.every((m) => m.freshAt > began);
      // Asked for this call, and OneDrive didn't answer.
      final isCutOff = mirrors.any((m) => m.triedAt > began && m.freshAt != m.triedAt);
      final (:folders, :oldest, why: reason) = await _read(mirrors);
      _requireSignIn();
      // A filing may have been refused while they were read.
      _requireNoRefusal(mirrors);
      if (folders != null && isFresh) return (folders: folders, oldest: null);
      if (folders != null && (isCutOff || !inTime)) return (folders: folders, oldest: oldest);
      why = reason ?? changing;
      if (!inTime) throw StorageUnavailable(why == incomplete ? loading : why);
      if (isCutOff && reason == incomplete) throw const StorageUnavailable(incomplete);
    }
    throw StorageUnavailable(why);
  }

  static void _requireNoRefusal(List<FolderMirror> mirrors) {
    if (mirrors.any((m) => m.isSignInRefused)) throw const StorageUnavailable(signedOut);
    if (mirrors.any((m) => m.isRefused)) throw const StorageUnavailable(refused);
  }

  void _requireSignIn() {
    if (_closed || !signIn.isSignedIn) throw const StorageUnavailable(signedOut);
  }

  // Whether a refresh of all copies ended within [limit]. Calls share one; it goes
  // on when nobody waits any more.
  Future<bool> _refreshed(Duration limit) async {
    final running = _refreshing ??= _refreshAll().whenComplete(() => _refreshing = null);
    if (limit <= Duration.zero) return false;
    return running.then((_) => true).timeout(limit, onTimeout: () => false);
  }

  Future<void> _refreshAll() async {
    while (_reading.isNotEmpty) {
      await Future.wait(_reading.toList());
    }
    if (_closed) return;
    final number = ++_moment;
    await Future.wait([for (final m in _mirrors.values.toList()) m.refresh(number)]);
  }

  // The copies of [mirrors] with their files' bytes, or why there is no answer in
  // them.
  Future<({List<HeldFolder>? folders, DateTime? oldest, String? why})> _read(List<FolderMirror> mirrors) async {
    final done = Completer<void>();
    _reading.add(done.future);
    try {
      final before = [for (final m in mirrors) (rounds: m.rounds, copy: m.copy, gone: m.gone)];
      if (before.any((b) => b.copy == null && b.gone == null)) return (folders: null, oldest: null, why: incomplete);
      DateTime? since, until;
      for (final b in before) {
        final from = b.copy?.since ?? b.gone!.since, to = b.copy?.listedAt ?? b.gone!.until;
        if (since == null || from.isAfter(since)) since = from;
        if (until == null || to.isBefore(until)) until = to;
      }
      // Each folder is known to have been so for a time. Only when those times have
      // a moment in common were they all so at once.
      if (since != null && since.isAfter(until!)) return (folders: null, oldest: null, why: changing);
      final folders = <HeldFolder>[];
      for (final (i, m) in mirrors.indexed) {
        final copy = before[i].copy;
        if (copy == null) continue;
        final label = m.label, files = await m.read(copy);
        if (files == null) return (folders: null, oldest: null, why: incomplete);
        // As in a folder here: one without pages or a binder file is no binder's.
        if (files.isNotEmpty) folders.add(HeldFolder(m.key, files, label: label));
      }
      final isSame = mirrors.indexed.every((e) => _mirrors[e.$2.key] == e.$2 && e.$2.rounds == before[e.$1].rounds);
      if (!isSame || _mirrors.length != mirrors.length) return (folders: null, oldest: null, why: changing);
      folders.sort((a, b) => a.key.compareTo(b.key));
      return (folders: folders, oldest: until, why: null);
    } finally {
      _reading.remove(done.future);
      done.complete();
    }
  }

  /// The folder [item] of the drive (the top when null) with the folders in it, for
  /// the owner. Throws a [StorageUnavailable] when OneDrive doesn't show it.
  Future<CloudFolder> browse(String? item) async {
    try {
      return await _browse(item);
    } on StorageUnavailable catch (e) {
      throw StorageUnavailable(_forOwner(e.message));
    }
  }

  Future<CloudFolder> _browse(String? item) async {
    _requireSignIn();
    final drive = _choices.now!.account.drive;
    try {
      final folder = item == null ? null : await _graph.getItem(drive, item);
      if (folder != null && (!folder.isFolder || folder.isSpecial || folder.deleted)) throw const StorageUnavailable(noFolder);
      final isTop = folder == null || folder.isRoot;
      final names = <String>[];
      if (!isTop) {
        names.add(folder.name ?? '');
        for (var at = folder.parentId, i = 0; at != null && i < 100; i++) {
          final above = await _graph.getItem(drive, at);
          if (above.isRoot) break;
          names.insert(0, above.name ?? '');
          at = above.parentId;
        }
      }
      final inside = await _graph.listFolders(driveId: drive, parentItemId: isTop ? null : folder.id);
      Future<bool> isBinder(String id) async => switch (await _graph.childNamed(drive, id, binderFileName)) {
        final f? => !f.isFolder && !f.isSpecial,
        null => false,
      };
      final binders = await Future.wait([for (final f in inside.take(_lookedInto)) isBinder(f.id)]);
      return (
        item: isTop ? '' : folder.id,
        path: names.join('/'),
        above: isTop ? null : (item: names.length < 2 ? null : folder.parentId),
        isBinder: !isTop && await isBinder(folder.id),
        isAllChecked: inside.length <= _lookedInto,
        folders: [
          for (final (i, f) in inside.indexed) (item: f.id, name: f.name ?? '', isBinder: i < binders.length && binders[i]),
        ],
      );
    } on SignedOutException {
      throw const StorageUnavailable(signedOut);
    } on RemoteUnauthorized {
      throw const StorageUnavailable(signedOut);
    } on RemoteNotFound {
      throw const StorageUnavailable(noFolder);
    } on RemoteException catch (e) {
      if (e.statusCode == 403) throw const StorageUnavailable(notShown);
      throw const StorageUnavailable('OneDrive can\'t be reached now. Try again later.');
    }
  }

  static const String noFolder = 'That folder isn\'t on this OneDrive any more.';
  static const String notShown = 'Microsoft doesn\'t let this server open that folder.';

  /// Stops everything that runs here, and completes when it has ended.
  @override
  Future<void> close() async {
    _closed = true;
    final stopped = [for (final m in _mirrors.values) m.stop()];
    _clock.close();
    _http.close();
    await Future.wait([signIn.close(), ...stopped]);
    await _following;
    await _inboxes?.idle;
    await _refreshing;
    await _copies.idle;
  }
}
