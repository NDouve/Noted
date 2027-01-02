// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:noted_core/noted_core.dart';

import '../notebook.dart' show BinderSection, InboxPageData, Notebook, NotebookInbox;
import 'ai_access_service.dart';
import 'local_server.dart';

/// The label of every Reader code Connect an AI makes. The name it is saved under
/// is another one: a label is shown and logged, a name never.
const String localReaderLabel = 'AI apps on this computer';

/// The field that marks a code in this device's code store as made by Connect an
/// AI. It stays when the code's saved name is removed or its label changed.
const String localReaderMark = 'madeBySetup';

/// Derives a phrase's key; a test passes a cheap one.
typedef LocalKeyDerive = Future<Uint8List> Function(String phrase, String salt);

/// Whether a binder can be allowed now, or why not.
enum LocalBinderState {
  ready,

  /// The folder can't be read now, or holds another binder.
  unavailable,

  /// The binder file is marked as locked or encrypted.
  locked,

  /// The drive gives no folder ids (FAT, exFAT).
  noIdentity,

  /// Two folders in Noted hold this binder.
  twice,

  /// Allowed once, and no longer in Noted's list of binders.
  gone,
}

/// Why nothing can be filed to the inbox [data] tells of, or null: also when
/// Noted hasn't read it yet, and when there is no `Inbox.md`, which the first
/// filing makes.
String? inboxFilingProblem(InboxPageData? data) {
  if (data == null || !data.exists) return null;
  if (data.headerless) {
    return "Inbox.md has no Noted header. On this binder's Inbox page, choose Use Inbox.md as the inbox.";
  }
  // With a [InboxPageData.refusal] the binder file is the newer one, which stops no filing.
  if (data.newerFormat && data.refusal == null) return 'Inbox.md is from a newer Noted. Update Noted.';
  final why = data.notice;
  return why == null || why.endsWith('.') ? why : '$why.';
}

/// One binder on the screen, with what the grants file on disk gives it now.
final class LocalBinderRow {
  const LocalBinderRow({
    required this.key,
    required this.title,
    required this.path,
    required this.state,
    this.binderId,
    this.folderId,
    this.identity,
    this.grant,
    this.moved = false,
    this.renamed = false,
    this.readerGone = false,
    this.guarded = false,
    this.inboxProblem,
  });

  /// The folder's path in Noted's list, or the binder's id when it is
  /// [LocalBinderState.gone].
  final String key;
  final String title;
  final String path;
  final LocalBinderState state;

  /// Null when the binder file wasn't read.
  final String? binderId;

  /// The folder now, with its links resolved, and its identity.
  final String? folderId;
  final String? identity;

  /// What the file on disk holds for this binder.
  final LocalGrant? grant;

  /// The folder isn't the one that was chosen: the grant gives nothing.
  final bool moved;

  /// The folder is the one that was chosen, under another name: the grant holds,
  /// and gets the new path at the next change.
  final bool renamed;

  /// The Reader code behind the Privileged pages can't be used.
  final bool readerGone;

  /// The binder's own AI access is Guarded.
  final bool guarded;

  /// Why nothing can be filed to its `Inbox.md`, as far as Noted has read it
  /// ([inboxFilingProblem]).
  final String? inboxProblem;

  /// What the AI apps may do in it now, beyond the pages set to Open.
  String get nowText {
    final g = grant;
    if (g == null) return 'Allowed now: nothing';
    final works = state == LocalBinderState.ready && !moved && !readerGone;
    final files = g.permission == LocalGrantPermission.readAndFile;
    // Guarded is about reading.
    final base = !works || guarded && !files
        ? 'nothing'
        : guarded
        ? 'file to Inbox'
        : g.permission == LocalGrantPermission.read
        ? 'read'
        : 'read and file to Inbox';
    final phrase = switch (g.binding?.fallback) {
      null => '',
      LocalGrantFallback.nothing => '. Without the project phrase: nothing, not even Open pages',
      LocalGrantFallback.readOnly => '. Without the project phrase: read, no changes',
    };
    return 'Allowed now: $base$phrase';
  }

  /// What the user has to know or do about it; null: nothing.
  String? get problemText {
    if (state == LocalBinderState.gone) {
      return 'This binder is no longer in Noted. Choose Nothing and Save to remove it.';
    }
    if (state == LocalBinderState.locked) return "A locked binder can't be read by an AI.";
    if (state == LocalBinderState.twice) return 'Two folders hold this binder. Remove one from Noted first.';
    if (state == LocalBinderState.unavailable) return "This folder can't be read now.";
    if (state == LocalBinderState.noIdentity) {
      return "This drive can't tell Noted whether the folder is still the same one, so it can't be allowed here. "
          'Open pages and codes work as before.';
    }
    if (moved) return 'This folder was moved or replaced since you chose it.';
    if (readerGone) return "Its Reader code can't be used now. Save makes a new one.";
    if (guarded) return 'Guarded: AI reads nothing here. To change that, open Binder settings, AI access.';
    return null;
  }

  /// Whether Read can be chosen for a binder that has no grant that stands.
  bool get canAllow => state == LocalBinderState.ready;
}

/// What a choice for a binder was made on: the list's revision, and which binder
/// and folder it was.
typedef LocalBasis = ({String? revision, String? binderId, String? identity});

/// What the user chose for one binder.
final class LocalChoice {
  const LocalChoice({required this.permission, this.fallback, this.phrase, this.again = false});

  /// Null: Nothing.
  final LocalGrantPermission? permission;

  /// What a call without the project phrase gets; null: no phrase is asked for.
  final LocalGrantFallback? fallback;

  /// A new project phrase as typed; null keeps the one there is.
  final String? phrase;

  /// Allow the folder as it is now in the place of the one chosen before.
  final bool again;
}

/// The setup of the AI apps on this computer (the screen in Settings, Connect an
/// AI): what the grants file gives now, and the steps of a change.
///
/// What needs no new Reader code (a binder taken away, a phrase, a change to one
/// that stays) is published first, and the Reader codes no longer named are
/// revoked last. In between, a binder that is added gets its Reader code, saved
/// under a name of Noted's own and approved, and is published after that. So a
/// failure at any step leaves less access, never more, and the rows are read
/// again from the disk after each change.
class LocalAiService extends ChangeNotifier {
  LocalAiService({
    required this.access,
    required this.grants,
    required this._binders,
    this._inboxProblem,
    LocalKeyDerive? derive,
    Future<LocalServer> Function()? findServer,
  }) : _derive = derive ?? _deriveInIsolate,
       _findServer = findServer ?? (() => findLocalServer(access.aliasNotice == null ? access.aliases?.dir : null));

  /// Over [notebook]'s binders and AI codes; null where there are none (mobile).
  static LocalAiService? of(Notebook notebook) {
    final access = notebook.aiAccess;
    if (access == null) return null;
    final dir = access.aliases?.dir;
    return LocalAiService(
      access: access,
      grants: dir == null ? null : LocalGrantStore(dir),
      binders: () => notebook.binders,
      inboxProblem: (path) => inboxFilingProblem(notebook.inboxData(path)),
    );
  }

  final AiAccessService access;

  /// Null when Noted can't find its folder on this computer.
  final LocalGrantStore? grants;
  final List<BinderSection> Function() _binders;
  final String? Function(String binderPath)? _inboxProblem;
  final LocalKeyDerive _derive;
  final Future<LocalServer> Function() _findServer;

  static Future<Uint8List> _deriveInIsolate(String phrase, String salt) =>
      Isolate.run(() => deriveProjectKey(phrase, salt));

  /// The binders, and the grants whose binder isn't in Noted any more.
  List<LocalBinderRow> rows = const [];

  /// Why the grants file gives nothing; null when it can be used, also when
  /// there is none yet.
  LocalGrantsProblem? problem;

  /// The path of this Noted's AI server on this computer; null: [serverText]
  /// says why not.
  String? get server => _server.path;
  LocalServer _server = (state: LocalServerState.missing, path: null);

  /// What to do about a server that isn't offered; null when it is.
  String? get serverText {
    final said = switch (_server.state) {
      LocalServerState.ready => null,
      LocalServerState.missing => "The Noted server isn't installed on this computer.",
      LocalServerState.unconfirmed => "The Noted server on this computer isn't confirmed as this Noted's version.",
    };
    if (said == null) return null;
    return Platform.isWindows ? "$said Run register-mcp.ps1 from Noted's folder, then open this again." : said;
  }

  /// Whether the last change stopped because the list, the binders or their
  /// folders changed meanwhile: what the user had set was about other rows.
  bool outdated = false;

  bool loaded = false;
  bool busy = false;
  bool _disposed = false;
  LocalGrants? _current;

  /// Whether something is allowed, so there is something to disconnect.
  bool get anyAllowed => _current?.grants.isNotEmpty ?? false;

  LocalBasis basisOf(LocalBinderRow row) =>
      (revision: _current?.revision, binderId: row.binderId, identity: row.identity);

  /// Whether a choice made on [basis] is still about what [rows] show. A list, a
  /// binder or a folder that can't be told, then or now, never is.
  bool standsOn(String key, LocalBasis basis) {
    final row = rows.where((r) => r.key == key).firstOrNull;
    return row != null &&
        problemText == null &&
        row.binderId != null &&
        row.identity != null &&
        basis == basisOf(row);
  }

  /// What to say in the place of the binders; null: they can be set.
  String? get problemText => grants == null
      ? "Noted can't find its own folder on this computer, so AI apps can't be set up here."
      : switch (problem) {
          null || LocalGrantsProblem.missing => null,
          LocalGrantsProblem.damaged =>
            "The list of allowed binders can't be read. No AI has access through it, and project phrases don't hold "
                'now. Start over makes a new, empty list and keeps the damaged file beside it.',
          LocalGrantsProblem.newer =>
            'A newer Noted made the list of allowed binders. This one leaves it as it is. Update Noted to change it.',
          LocalGrantsProblem.unreadable =>
            "The list of allowed binders can't be read now. Close this and try again in a moment.",
        };

  /// The client configuration that starts the server, as JSON; null when none is
  /// offered.
  String? get configuration => server == null
      ? null
      : const JsonEncoder.withIndent('  ').convert({
          'mcpServers': {
            'noted': {'command': server, 'args': <String>[]},
          },
        });

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// Reads the grants file and the binders' folders again. A folder that only has
  /// another name gets its new path in the file. One that ends after a later one
  /// changes nothing: it read the file before a change that one has seen.
  Future<void> refresh() async {
    final turn = ++_begun;
    _read();
    final server = await _findServer();
    if (!_show(turn, await _rows())) return;
    _server = server;
    if (_followRenames()) {
      _read();
      if (!_show(turn, await _rows())) return;
    }
    loaded = true;
    _notify();
  }

  // The refreshes begun, and the latest of them whose rows were shown.
  int _begun = 0, _shown = 0;

  bool _show(int turn, List<LocalBinderRow> read) {
    if (turn < _shown) return false;
    _shown = turn;
    rows = read;
    return true;
  }

  void _read() {
    final file = grants?.read();
    problem = file?.problem;
    _current = file?.grants;
  }

  // Whether the file has to be read again. A failure changes nothing: the server
  // follows the new name by itself, and the next save writes it.
  bool _followRenames() {
    final (store, cur) = (grants, _current);
    if (store == null || cur == null || !rows.any((r) => r.renamed)) return false;
    final paths = {
      for (final r in rows)
        if (r.renamed) r.grant!.binderId: r.folderId!,
    };
    try {
      store.publish(
        [for (final g in cur.grants) _at(g, paths[g.binderId] ?? g.folderId)],
        salt: cur.salt,
        replaces: cur.revision,
      );
    } on Object {
      // The disk says how far it came.
    }
    return true;
  }

  static LocalGrant _at(LocalGrant g, String folderId) => LocalGrant(
    binderId: g.binderId,
    folderId: folderId,
    identity: g.identity,
    permission: g.permission,
    readerAlias: g.readerAlias,
    binding: g.binding,
  );

  Future<List<LocalBinderRow>> _rows() async {
    final left = [...?_current?.grants];
    final sections = _binders();
    final ids = [for (final s in sections) s.binder?.id];
    final folders = [for (final s in sections) await _folderOf(s.path)];
    final known = [
      for (final (i, f) in folders.indexed)
        if (f.folderId case final path?) (path: path, binderId: ids[i], identity: f.identity),
    ];
    final out = <LocalBinderRow>[];
    for (final (i, s) in sections.indexed) {
      final id = ids[i];
      final (:folderId, :identity) = folders[i];
      final here = s.available && s.other == null && s.hold == null && !s.missing && folderId != null;
      final twice = id != null && ids.where((i) => i == id).length > 1;
      final state = twice
          ? LocalBinderState.twice
          : s.binder != null && _isLocked(s.binder!)
          ? LocalBinderState.locked
          : !here || id == null
          ? LocalBinderState.unavailable
          : identity == null
          ? LocalBinderState.noIdentity
          : LocalBinderState.ready;
      // By the binder; by the folder while its file can't say which it is.
      final at = left.indexWhere(
        (g) => id == null || twice ? _samePath(g.folderId, folderId ?? s.path) : g.binderId == id,
      );
      final grant = at < 0 ? null : left.removeAt(at);
      final samePath = grant != null && _samePath(grant.folderId, folderId ?? s.path);
      final renamed = grant != null && !samePath && folderId != null && renamedGrantFolder(grant, known) == folderId;
      out.add(
        LocalBinderRow(
          key: s.path,
          title: s.title,
          path: s.path,
          state: state,
          binderId: id,
          folderId: folderId,
          identity: identity,
          grant: grant,
          moved: grant != null && !renamed && (grant.identity != identity || !samePath),
          renamed: renamed,
          readerGone: grant != null && !_readerStands(grant.readerAlias, grant.binderId),
          guarded: (s.binder?.aiAccess ?? defaultAiAccess) == AiAccess.guarded,
          inboxProblem: _inboxProblem?.call(s.path),
        ),
      );
    }
    for (final g in left) {
      out.add(
        LocalBinderRow(
          key: g.binderId,
          title: g.folderId.split(RegExp(r'[\\/]')).last,
          path: g.folderId,
          state: LocalBinderState.gone,
          binderId: g.binderId,
          grant: g,
        ),
      );
    }
    return out;
  }

  static Future<({String? folderId, String? identity})> _folderOf(String path) async {
    try {
      final folder = await Directory(path).resolveSymbolicLinks();
      return (folderId: folder, identity: folderIdentity(folder));
    } on Object {
      return (folderId: null, identity: null);
    }
  }

  // As the AI server decides it.
  static bool _isLocked(Binder b) =>
      b.fields['locked']?.text == 'true' || b.fields.containsKey('encryption') || b.fields.containsKey('password');

  static bool _samePath(String a, String b) {
    String key(String p) {
      final s = p.replaceAll(RegExp(r'[\\/]+'), '/').replaceAll(RegExp(r'/$'), '');
      return Platform.isWindows ? s.toLowerCase() : s;
    }

    return key(a) == key(b);
  }

  // Whether the code saved under [alias] is a live, approved Reader of the binder.
  bool _readerStands(String alias, String binderId) {
    try {
      final id = access.aliases?.read().named(alias)?.codeId;
      final c = id == null ? null : access.store.read().code(id);
      return c != null &&
          !c.isRevoked &&
          !c.isExpired(DateTime.now()) &&
          c.isApproved &&
          c.role == AiCodeRole.reader &&
          c.target.kind == AiCodeTargetKind.binder &&
          c.target.id == binderId;
    } on Object {
      return false;
    }
  }

  /// Makes [choices] (by [LocalBinderRow.key]) what is allowed; a binder that
  /// isn't among them stays as it is. Null when all of it was done, else what to
  /// tell the user.
  Future<String?> save(Map<String, LocalChoice> choices) => _run(() => _save(choices));

  /// Takes every grant away at once, then revokes their Reader codes.
  Future<String?> disconnectAll() => _run(() async {
    final r = grants!.removeAll();
    if (r == LocalGrantSave.saved || r == LocalGrantSave.unconfirmed) {
      final left = await _revokeLeftovers();
      if (r != LocalGrantSave.saved) return saveText(r);
      final List<AiCode> codes;
      try {
        codes = access.store.read().codes;
      } on AiAccessUnreadable {
        return "Disconnected. No binder is allowed. Noted couldn't read its codes, so a Reader code it made may be left. "
            "When Noted can read them again, look in Binder settings, AI access, and revoke what you don't need.";
      }
      if (left != null && access.aliases!.read().usable) return left;
      final said = [?_maybeOurs(codes), ?left];
      return said.isEmpty ? null : said.join(' ');
    }
    return saveText(r);
  });

  // The live Readers among [codes] that look like Noted's own but have neither its mark (an
  // earlier Noted made none) nor a saved name: the user's own can look the same,
  // so they are named, not revoked. Null when there is none. With the saved names
  // unreadable any Reader without the mark may be Noted's own.
  String? _maybeOurs(List<AiCode> codes) {
    final saved = access.aliases!.read();
    if (!saved.usable) {
      bool isLeft(AiCode c) =>
          _isBinderReader(c) && c.extra[localReaderMark] != true && !c.isRevoked && !c.isExpired(DateTime.now());
      return codes.any(isLeft)
          ? "Disconnected. No binder is allowed. Noted couldn't read the saved names of its codes, so a Reader code it "
                'made may be left and still work. Look in Binder settings, AI access, and revoke what you don\'t need.'
          : null;
    }
    final titles = {for (final s in _binders()) ?s.binder?.id: s.title};
    final left = [
      for (final c in codes)
        if (c.label == localReaderLabel &&
            _isBinderReader(c) &&
            c.extra[localReaderMark] != true &&
            !c.isRevoked &&
            !c.isExpired(DateTime.now()) &&
            saved.namesOf(c.id).isEmpty)
          titles[c.target.id] ?? 'a binder that is not in Noted now',
    ];
    return left.isEmpty
        ? null
        : 'Disconnected. No binder is allowed. A Reader code called "$localReaderLabel" is left for '
              "${left.toSet().join(', ')}. Noted can't tell whether it was made here, so it still works. "
              "If you don't need it, revoke it in Binder settings, AI access.";
  }

  static bool _isBinderReader(AiCode c) => c.role == AiCodeRole.reader && c.target.kind == AiCodeTargetKind.binder;

  /// Puts a new, empty list in the place of a damaged one, which is kept.
  Future<String?> startOver() => _run(() async {
    final r = grants!.startOver();
    return r == LocalGrantSave.saved ? await _revokeLeftovers() : saveText(r);
  });

  Future<String?> _run(Future<String?> Function() change) async {
    if (busy) return 'Noted is still saving.';
    if (grants == null) return problemText;
    busy = true;
    outdated = false;
    _notify();
    try {
      return await change();
    } on AiAccessException catch (e) {
      return e.message;
    } on Object {
      return "Noted couldn't save this.";
    } finally {
      try {
        await refresh();
      } finally {
        busy = false;
        _notify();
      }
    }
  }

  String _outdated() {
    outdated = true;
    return saveText(LocalGrantSave.changed);
  }

  Future<String?> _save(Map<String, LocalChoice> choices) async {
    if (!loaded) return 'Noted is still reading the list.';
    final store = grants!;
    final before = _current;
    // What is on the screen is what the user decided on.
    if (store.read().grants?.revision != before?.revision) return _outdated();
    if (problemText case final text?) return text;
    // The binders as they are now: one taken off Noted's list, or a folder that is
    // another one, isn't what the user decided on.
    final seen = {for (final r in rows) r.key: r};
    rows = await _rows();
    final now = {for (final r in rows) r.key: r};
    for (final MapEntry(:key, value: choice) in choices.entries) {
      final (was, row) = (seen[key], now[key]);
      // Null: it couldn't be read, now or then.
      bool same(String? a, String? b) => a == b || a == null || b == null;
      // A folder that gets a new grant was known when it was chosen.
      final fresh = choice.permission != null && (row?.grant == null || choice.again);
      if (row == null ||
          (fresh && row.canAllow && (was?.identity == null || was?.binderId == null)) ||
          !same(was?.binderId, row.binderId) ||
          (choice.permission != null && !same(was?.identity, row.identity))) {
        return _outdated();
      }
    }
    final salt = before?.salt ?? newProjectSalt();

    // Everything that can be refused is, and the slow keys are made, before
    // anything is written.
    final next = <LocalGrant>[];
    final needReader = <String>{};
    final keys = <String, Uint8List>{};
    final added = <LocalBinderRow>[];
    for (final row in rows) {
      final old = row.grant;
      final choice = choices[row.key];
      if (choice == null && old == null) continue;
      if (choice != null && choice.permission == null) continue;
      final fresh = old == null || (choice?.again ?? false);
      if (fresh && !row.canAllow) return '${row.title}: ${row.problemText}';
      LocalGrantBinding? binding = old?.binding;
      if (choice != null) {
        final fallback = choice.fallback;
        final phrase = choice.phrase?.trim();
        if (fallback == null) {
          binding = null;
        } else if (phrase != null || binding == null) {
          if (phrase == null || phrase.isEmpty) return 'Type the project phrase for ${row.title}.';
          final key = keys[phrase] ??= await _derive(phrase, salt);
          final own = newProjectSalt();
          binding = LocalGrantBinding(own, projectKeyHash(key, own), fallback);
        } else {
          binding = LocalGrantBinding(binding.salt, binding.hash, fallback);
        }
      }
      if (fresh) added.add(row);
      final binderId = fresh ? row.binderId! : old.binderId;
      // A Reader isn't made for a folder that can't be allowed now.
      if (old == null || (!_readerStands(old.readerAlias, old.binderId) && row.canAllow)) needReader.add(binderId);
      next.add(
        LocalGrant(
          binderId: binderId,
          folderId: fresh || row.renamed ? row.folderId! : old.folderId,
          identity: fresh ? row.identity! : old.identity,
          permission: choice?.permission ?? old!.permission,
          readerAlias: old?.readerAlias ?? '',
          binding: binding,
        ),
      );
    }

    // What needs no new Reader first: something taken away is gone even when a
    // step after this fails.
    var revision = before?.revision;
    // The keys and the codes take a while: what is newly allowed must still be in
    // Noted's list right before each publication.
    bool stillListed() {
      final sections = _binders();
      return added.every((r) => sections.any((s) => s.path == r.key && s.binder?.id == r.binderId));
    }

    LocalGrantSave publish(List<LocalGrant> set) {
      if (!stillListed()) {
        outdated = true;
        return LocalGrantSave.changed;
      }
      try {
        final r = store.publish(set, salt: salt, replaces: revision);
        if (r == LocalGrantSave.changed) outdated = true;
        if (r == LocalGrantSave.saved) revision = store.wrote;
        return r;
      } on Object {
        // It isn't known how far it came: the disk says.
        return LocalGrantSave.unconfirmed;
      }
    }

    final kept = [
      for (final g in next)
        if (g.readerAlias.isNotEmpty) g,
    ];
    final first = !listEquals(kept, before?.grants ?? const []);
    if (first) {
      final r = publish(kept);
      // Unconfirmed, it may have landed: what no grant names goes all the same.
      if (r != LocalGrantSave.saved) {
        if (r == LocalGrantSave.unconfirmed) await _revokeLeftovers();
        return saveText(r);
      }
    }

    final made = <String>[];
    String? failure;
    var unsure = false;
    try {
      for (final (i, g) in next.indexed) {
        if (!needReader.contains(g.binderId)) continue;
        next[i] = LocalGrant(
          binderId: g.binderId,
          folderId: g.folderId,
          identity: g.identity,
          permission: g.permission,
          readerAlias: await _makeReader(g.binderId, made),
          binding: g.binding,
        );
      }
    } on AiAccessException catch (e) {
      failure = e.message;
    } on Object {
      failure = "Noted couldn't make the Reader code.";
    }
    if (failure == null && made.isNotEmpty) {
      final r = publish(next);
      if (r != LocalGrantSave.saved) failure = saveText(r);
      unsure = r == LocalGrantSave.unconfirmed;
    }
    // Unconfirmed, they may be allowed: only the rows can say.
    if (failure != null && first && !unsure) {
      failure = "Your other changes were saved, but the binders you added aren't allowed yet.";
    }
    // By what the disk holds now, whatever the steps above answered.
    final left = await _revokeLeftovers(made: made);
    if (failure == null) {
      // Another window's clean-up can have taken a new Reader before the grant
      // that names it was there.
      final lost = [
        for (final g in next)
          if (needReader.contains(g.binderId) && !_readerStands(g.readerAlias, g.binderId))
            rows.firstWhere((r) => r.binderId == g.binderId).title,
      ];
      if (lost.isNotEmpty) failure = "The Reader code for ${lost.join(', ')} can't be used now. Save again.";
    }
    return failure ?? left;
  }

  // A Reader code for the binder, saved under a name of Noted's own and approved.
  // Its id goes in [made] as soon as it exists; the mark is saved with it, so a stop
  // at any step leaves none that can't be told as Noted's own.
  Future<String> _makeReader(String binderId, List<String> made) async {
    final name = localReaderAlias(newId());
    final code = await access.issue(AiCodeTarget.binder(binderId), role: AiCodeRole.reader, label: localReaderLabel, extra: const {localReaderMark: true});
    final id = parseAiToken(code)!.id;
    made.add(id);
    final saved = access.aliases!.save(name, code);
    if (saved != AiAliasSave.saved) throw AiAccessException(AiAccessService.aliasFailureText(saved));
    access.store.approveCode(id);
    access.changed();
    if (!_readerStands(name, binderId)) throw const AiAccessException("The Reader code Noted made can't be used.");
    return name;
  }

  // Revokes the Reader codes of Noted's own that no grant on disk names, and those
  // just [made] that none names or when the disk can't say. A code is Noted's own
  // by its mark, or by its name, its label, its role and its target together. One
  // that a grant names by any of its saved names stays. Null when none is left.
  Future<String?> _revokeLeftovers({List<String> made = const []}) async {
    final file = grants!.read();
    final ids = <String>{};
    var done = true;
    if (file.grants == null && file.problem != LocalGrantsProblem.missing) {
      ids.addAll(made);
    } else {
      final used = {for (final g in file.grants?.grants ?? const <LocalGrant>[]) g.readerAlias};
      final saved = access.aliases!.read();
      try {
        for (final c in access.store.read().codes) {
          if (!_isBinderReader(c)) continue;
          final names = saved.namesOf(c.id);
          if (names.any(used.contains)) continue;
          if (c.extra[localReaderMark] == true) {
            // Names that can't be read may be the ones the grants use.
            if (saved.usable || used.isEmpty) {
              if (!c.isRevoked || names.isNotEmpty) ids.add(c.id);
            } else {
              done = done && c.isRevoked;
            }
          } else if (c.label == localReaderLabel && names.any(isLocalReaderAlias)) {
            ids.add(c.id);
          }
        }
        ids.addAll(made.where((id) => saved.namesOf(id).isEmpty));
      } on AiAccessUnreadable {
        done = false;
      }
    }
    for (final id in ids) {
      try {
        // Its code may be gone from the store already, and only the name be left.
        if (access.store.read().code(id)?.isRevoked ?? true) {
          access.removeAliasesOf([id]);
        } else {
          await access.revoke(id);
        }
      } on Object {
        done = false;
      }
    }
    return done
        ? null
        : "A Reader code Noted made for this couldn't be revoked. Noted never offers it to an AI and tries again at "
              'the next save.';
  }

  /// What a change that ended in [r] says; the rows below it say what is allowed.
  static String saveText(LocalGrantSave r) => switch (r) {
    LocalGrantSave.saved => '',
    LocalGrantSave.changed => 'The list changed meanwhile, so nothing was saved. Look at it and save again.',
    LocalGrantSave.invalid => 'Nothing was saved: a folder is on the list twice. Set one of them to Nothing.',
    LocalGrantSave.busy => 'The list is in use, so nothing was saved. Try again in a moment.',
    LocalGrantSave.unusable => "Noted can't use the list on this computer, so nothing was saved.",
    LocalGrantSave.notRestricted =>
      "Noted couldn't limit its folder to your account, so nothing was saved and the old list stays.",
    LocalGrantSave.failed => 'Nothing was saved: the list could not be written.',
    LocalGrantSave.unconfirmed => "Noted couldn't confirm the change. This is what is allowed now.",
  };
}
