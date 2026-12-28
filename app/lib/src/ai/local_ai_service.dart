// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:noted_core/noted_core.dart';

import '../notebook.dart' show BinderSection, Notebook;
import 'ai_access_service.dart';

/// Whether the screen offers "Read and file to Inbox". The AI server has no tool
/// that files yet; everything else is in place for
/// [LocalGrantPermission.readAndFile].
const bool localFilingOffered = false;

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
    this.readerGone = false,
    this.guarded = false,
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

  /// The Reader code behind the Privileged pages can't be used.
  final bool readerGone;

  /// The binder's own AI access is Guarded.
  final bool guarded;

  /// What the AI apps may do in it now, beyond the pages set to Open.
  String get nowText {
    final g = grant;
    if (g == null) return 'Allowed now: nothing';
    final works = state == LocalBinderState.ready && !moved && !readerGone && !guarded;
    final base = !works
        ? 'nothing'
        : g.permission == LocalGrantPermission.read
        ? 'read'
        : 'read and file to Inbox';
    final phrase = switch (g.binding?.fallback) {
      null => '',
      LocalGrantFallback.nothing => '. Without the project phrase: nothing, not even Open pages',
      LocalGrantFallback.readOnly => '. Without the project phrase: read only',
    };
    return 'Allowed now: $base$phrase';
  }

  /// What the user has to know or do about it; null: nothing.
  String? get problemText {
    if (state == LocalBinderState.gone) return 'This binder is no longer in Noted.';
    if (state == LocalBinderState.locked) return "A locked binder can't be read by an AI.";
    if (state == LocalBinderState.twice) return 'Two folders hold this binder. Remove one from Noted first.';
    if (state == LocalBinderState.unavailable) return "This folder can't be read now.";
    if (state == LocalBinderState.noIdentity) {
      return "This drive can't tell Noted whether the folder is still the same one, so it can't be allowed here. "
          'Open pages and codes work as before.';
    }
    if (moved) return 'This folder was moved, renamed or replaced since you chose it.';
    if (readerGone) return "Its Reader code can't be used now. Save makes a new one.";
    if (guarded) return 'This binder is Guarded: an AI reads nothing in it until you change its AI access.';
    return null;
  }

  /// Whether Read can be chosen for a binder that has no grant that stands.
  bool get canAllow => state == LocalBinderState.ready;
}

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
    LocalKeyDerive? derive,
    String? Function()? findServer,
  }) : _derive = derive ?? _deriveInIsolate,
       _findServer = findServer ?? (() => installedServer(access.aliasNotice == null ? access.aliases?.dir : null));

  /// Over [notebook]'s binders and AI codes; null where there are none (mobile).
  static LocalAiService? of(Notebook notebook) {
    final access = notebook.aiAccess;
    if (access == null) return null;
    final dir = access.aliases?.dir;
    return LocalAiService(
      access: access,
      grants: dir == null ? null : LocalGrantStore(dir),
      binders: () => notebook.binders,
    );
  }

  final AiAccessService access;

  /// Null when Noted can't find its folder on this computer.
  final LocalGrantStore? grants;
  final List<BinderSection> Function() _binders;
  final LocalKeyDerive _derive;
  final String? Function() _findServer;

  static Future<Uint8List> _deriveInIsolate(String phrase, String salt) =>
      Isolate.run(() => deriveProjectKey(phrase, salt));

  /// The binders, and the grants whose binder isn't in Noted any more.
  List<LocalBinderRow> rows = const [];

  /// Why the grants file gives nothing; null when it can be used, also when
  /// there is none yet.
  LocalGrantsProblem? problem;

  /// The path of the AI server on this computer; null: not installed.
  String? server;

  bool loaded = false;
  bool busy = false;
  bool _disposed = false;
  LocalGrants? _current;

  /// Whether something is allowed, so there is something to disconnect.
  bool get anyAllowed => _current?.grants.isNotEmpty ?? false;

  /// Whether a binder asks for a project phrase.
  bool get anyPhrase => _current?.grants.any((g) => g.binding != null) ?? false;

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

  /// The client configuration that starts the server, as JSON; null when it
  /// isn't installed.
  String? get configuration => server == null
      ? null
      : const JsonEncoder.withIndent('  ').convert({
          'mcpServers': {
            'noted': {'command': server, 'args': <String>[]},
          },
        });

  /// The installed AI server: in [folder] (where its installer puts it, beside
  /// the saved names), else beside this app. Only looked for, never started.
  static String? installedServer(Directory? folder, {String? app}) {
    final name = Platform.isWindows ? 'noted_mcp.exe' : 'noted_mcp';
    for (final dir in [?folder, File(app ?? Platform.resolvedExecutable).parent]) {
      final f = File('${dir.path}${Platform.pathSeparator}$name');
      if (f.existsSync()) return f.path;
    }
    return null;
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// Reads the grants file and the binders' folders again.
  Future<void> refresh() async {
    final store = grants;
    if (store != null) {
      final file = store.read();
      problem = file.problem;
      _current = file.grants;
    }
    server = _findServer();
    rows = await _rows();
    loaded = true;
    _notify();
  }

  Future<List<LocalBinderRow>> _rows() async {
    final left = [...?_current?.grants];
    final sections = _binders();
    final ids = [for (final s in sections) s.binder?.id];
    final out = <LocalBinderRow>[];
    for (final s in sections) {
      final id = s.binder?.id;
      final (:folderId, :identity) = await _folderOf(s.path);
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
          moved: grant != null && (grant.identity != identity || !_samePath(grant.folderId, folderId ?? s.path)),
          readerGone: grant != null && !_readerStands(grant.readerAlias, grant.binderId),
          guarded: (s.binder?.aiAccess ?? defaultAiAccess) == AiAccess.guarded,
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
      return (r == LocalGrantSave.saved ? null : saveText(r)) ?? left;
    }
    return saveText(r);
  });

  /// Puts a new, empty list in the place of a damaged one, which is kept.
  Future<String?> startOver() => _run(() async {
    final r = grants!.startOver();
    return r == LocalGrantSave.saved ? await _revokeLeftovers() : saveText(r);
  });

  Future<String?> _run(Future<String?> Function() change) async {
    if (busy) return 'Noted is still saving.';
    if (grants == null) return problemText;
    busy = true;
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

  Future<String?> _save(Map<String, LocalChoice> choices) async {
    if (!loaded) return 'Noted is still reading the list.';
    final store = grants!;
    final before = _current;
    // What is on the screen is what the user decided on.
    if (store.read().grants?.revision != before?.revision) return saveText(LocalGrantSave.changed);
    if (problemText case final text?) return text;
    final salt = before?.salt ?? newProjectSalt();

    // Everything that can be refused is, and the slow keys are made, before
    // anything is written.
    final next = <LocalGrant>[];
    final needReader = <String>{};
    final keys = <String, Uint8List>{};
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
      final binderId = fresh ? row.binderId! : old.binderId;
      // A Reader isn't made for a folder that can't be allowed now.
      if (old == null || (!_readerStands(old.readerAlias, old.binderId) && row.canAllow)) needReader.add(binderId);
      next.add(
        LocalGrant(
          binderId: binderId,
          folderId: fresh ? row.folderId! : old.folderId,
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
    LocalGrantSave publish(List<LocalGrant> set) {
      try {
        final r = store.publish(set, salt: salt, replaces: revision);
        if (r == LocalGrantSave.saved) revision = store.read().grants?.revision;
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
    }
    if (failure != null && first) {
      failure = "Your other changes were saved, but the binders you added aren't allowed yet. Save again.";
    }
    // By what the disk holds now, whatever the steps above answered.
    final left = await _revokeLeftovers(made: made);
    return failure ?? left;
  }

  // A Reader code for the binder, saved under a name of Noted's own and approved.
  // Its id goes in [made] as soon as it exists. Its label is the same name, so one
  // that never got its name is found too.
  Future<String> _makeReader(String binderId, List<String> made) async {
    final name = localReaderAlias(newId());
    final code = await access.issue(AiCodeTarget.binder(binderId), role: AiCodeRole.reader, label: name);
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
  // just [made] when the disk can't say. Null when none is left.
  Future<String?> _revokeLeftovers({List<String> made = const []}) async {
    final file = grants!.read();
    final ids = <String>{};
    var done = true;
    if (file.grants == null && file.problem != LocalGrantsProblem.missing) {
      ids.addAll(made);
    } else {
      final used = {for (final g in file.grants?.grants ?? const <LocalGrant>[]) g.readerAlias};
      bool leftover(String name) => isLocalReaderAlias(name) && !used.contains(name);
      final held = <String>{};
      for (final a in access.aliases!.read().aliases) {
        if (a.codeId case final id?) (leftover(a.name) ? ids : held).add(id);
      }
      try {
        for (final c in access.store.codes()) {
          if (!c.isRevoked && leftover(c.label) && !held.contains(c.id)) ids.add(c.id);
        }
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
