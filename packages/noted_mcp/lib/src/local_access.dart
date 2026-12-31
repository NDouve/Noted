// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:noted_core/noted_core_read.dart';

import 'alias_reader.dart';
import 'closed_access.dart';
import 'library.dart';
import 'local_filing.dart';
import 'local_grant_reader.dart';
import 'local_view.dart';
import 'project_keys.dart';
import 'tools.dart' show ToolOutput;
import 'toolbox.dart';

/// What the AI is told when a code may change something, but its binder is bound
/// to a project and the call didn't bring the project's phrase.
const String projectReadOnlyText =
    'This binder is read-only without its project key. Nothing was changed. Pass project_key if your project '
    "instructions give one. Don't ask the user for it.";

/// The policy of the local server's calls: which of the binders the user chose
/// count for a call, what a project phrase opens, which saved name a call without
/// one means, and that all of it still holds when the answer leaves.
///
/// Without a grants file every call is answered as if this weren't there.
final class LocalAccess {
  LocalAccess(Directory? dir, this._aliases, this._toolbox, {DeriveProjectKey? deriveKey})
    : _grants = LocalGrantReader(dir),
      _keys = ProjectKeys(deriveKey: deriveKey);

  final AliasReader _aliases;
  final NotedToolbox _toolbox;
  final LocalGrantReader _grants;
  final ProjectKeys _keys;

  /// How often an answer is worked out with the grants. When they changed under
  /// every one, the next is given without them; what a binding hides stays hidden.
  static const int tries = 3;

  /// A test hook: called when a call is about to look again whether its grants
  /// still hold, with the number of the try. For a read the answer is made and
  /// logged by then.
  Future<void> Function(int attempt)? beforeCheck;

  /// Files entries to the inboxes of the chosen binders. `file_to_inbox` takes no
  /// code, so it doesn't go through [answer].
  late final LocalFiling filing = LocalFiling(_grants, _aliases, _keys, _toolbox);

  // The tools that change nothing and issue nothing.
  static const Set<String> _reads = {
    'list_pages',
    'read_page',
    'read_box',
    'search',
    'describe_code',
    'merge_requests',
    'steward_info',
    'list_binder',
    'read_inbox',
  };

  // Those that answer without a code.
  static const Set<String> _needNoCode = {'list_pages', 'read_page', 'read_box', 'search', 'list_binder'};

  /// Answers one call of [tool]. [run] does it with the code to use; it runs in a
  /// zone that knows the call ([LocalCall.current]) and whether the code came from
  /// a saved name ([viaAliasKey]). A read is done again when the grants changed
  /// under it; a change is checked just before and done once.
  Future<ToolOutput> answer({
    required String tool,
    required Map<String, Object?> args,
    required String? code,
    required String? alias,
    required String? projectKey,
    required Future<ToolOutput> Function(String? code) run,
  }) async {
    final explicit = alias != null || (code != null && code.trim().isNotEmpty);
    final refused = NotedToolbox.refusedArguments(tool, args);
    final changes = !_reads.contains(tool);
    for (var attempt = 0; ; attempt++) {
      final last = attempt == tries;
      final grants = await _grants.read();
      // What no code could do is told before any grant counts. A malformed code
      // comes first, as without grants.
      if (refused != null && grants != null && grants.grants.isNotEmpty) {
        if (!explicit || alias != null || parseAiToken(code!.trim()) != null) return refused;
      }
      final view = await LocalView.of(grants, projectKey, _keys, grantsCount: !last);
      final call = LocalCall(view, _aliases, _grants);
      var token = alias == null ? code : (await _aliases.resolve(alias) ?? neverIssuedCode());
      var viaAlias = alias != null;
      ToolOutput? out;
      if (explicit) {
        if (view.restricts || view.binds && changes) {
          final (t, o, rests) = await _restricted(view, tool, token!);
          (token, out) = (t, o);
          call.restsOnGrants = rests && changes;
        }
      } else if (!_needNoCode.contains(tool) && view.chosen.isNotEmpty) {
        final fits = await _fitting(view, tool, args);
        if (fits == null) out = _unreadable();
        if (fits != null && fits.length > 1) out = _choose([for (final (alias, _) in fits) alias]);
        if (fits?.length == 1) {
          final (alias, grant) = fits!.single;
          (token, viaAlias) = (alias.code, true);
          call
            ..restsOnGrants = changes
            ..from = grant;
        }
      }
      Future<ToolOutput> go() => runZoned(() => run(token), zoneValues: {...call.zoneValues, viaAliasKey: viaAlias});
      if (!changes) out ??= await go();
      if (!last) {
        await beforeCheck?.call(attempt);
        if (!await _stands(call)) continue;
      }
      return out ?? await go();
    }
  }

  // Whether what [call] was answered by still holds: the same grants, the same
  // folders, and each Reader code that granted something.
  Future<bool> _stands(LocalCall call) async {
    if ((await _grants.read())?.revision != call.view.revision || !call.view.foldersStand) return false;
    for (final MapEntry(key: name, value: reader) in call.readers.entries) {
      if (await _aliases.resolve(name) != reader.code) return false;
      final refused = (await _toolbox.quietAccess.readCheck(reader.code)).refusal;
      if (refused == null) continue;
      // The app may have allowed what the file doesn't say yet.
      if (reader.byApp && (refused == AiLinkCode.notApproved || refused == AiLinkCode.busy)) continue;
      return false;
    }
    return true;
  }

  static ToolOutput _unreadable() => linkErrorOutput(AiLinkError(AiLinkCode.busy, storeUnreadableText));

  static ToolOutput _choose(List<AiAlias> fits) => (
    text: const JsonEncoder.withIndent('  ').convert({
      'status': 'choose_alias',
      'aliases': [for (final f in fits) f.name]..sort(),
    }),
    isError: true,
  );

  // What a call with the code [token] goes on with when a binding takes something
  // from it: the code, or one that was never issued when its binder doesn't exist
  // for the call (or the saved files don't say where the code belongs). A change
  // in a read-only binder is refused, by its reason only to who holds the key.
  // Last: whether a binding applies to the code, also one the phrase opened.
  Future<(String, ToolOutput?, bool)> _restricted(LocalView view, String tool, String token) async {
    final id = parseAiToken(token)?.id;
    if (id == null) return (token, null, false);
    final library = await NotedLibrary.load(_toolbox.dataDir);
    final folders = await view.foldersOf(library);
    final access = _toolbox.quietAccess;
    // Not a bad code: where it belongs can't be told until the codes are read.
    if (await access.storeUnreadable) return (token, view.restricts ? _unreadable() : null, true);
    final homes = await access.homesOf(id, library);
    final bound = homes.isEmpty || homes.any(folders.bound.contains);
    if (!view.restricts) return (token, null, bound);
    if (homes.isEmpty || homes.any(folders.hidden.contains)) return (neverIssuedCode(), null, false);
    if (_reads.contains(tool) || !homes.any(folders.readOnly.contains)) return (token, null, bound);
    if (!await access.holdsKey(token, tool, library)) return (neverIssuedCode(), null, false);
    return (token, (text: projectReadOnlyText, isError: true), false);
  }

  // The saved names whose code would do this call: approved, not expired or
  // revoked, of the right role, its target in a chosen binder and visible. A name
  // setup made is never one. With each, the grant of its binder. Null: there are
  // names, and their codes can't be read.
  Future<List<(AiAlias, LocalGrant)>?> _fitting(LocalView view, String tool, Map<String, Object?> args) async {
    final setup = {for (final g in view.chosen) g.readerAlias};
    final saved = [
      for (final a in await _aliases.saved())
        if (!setup.contains(a.name) && !isLocalReaderAlias(a.name)) a,
    ];
    if (saved.isEmpty) return const [];
    final library = await NotedLibrary.load(_toolbox.dataDir);
    final folders = await view.foldersOf(library);
    final open = {
      for (final f in folders.chosen.keys)
        if (_reads.contains(tool) || !folders.readOnly.contains(f)) f,
    };
    if (open.isEmpty) return const [];
    final access = _toolbox.quietAccess;
    if (await access.storeUnreadable) return null;
    return [
      for (final a in saved)
        if (await access.probe(a.code, tool, library) case final code?)
          if (_fits(code, tool, args, library, open, folders))
            (a, folders.chosen.entries.firstWhere((e) => code.page?.location.path == e.key || code.binderId == e.value.binderId).value),
    ];
  }

  static bool _fits(
    ProbedCode code,
    String tool,
    Map<String, Object?> args,
    NotedLibrary library,
    Set<String> open,
    LocalFolders folders,
  ) {
    // A box id is only unique on its page: without the page, one that this call
    // can see on several says no box. A folder listed twice (as a binder and on
    // its own) gives each page two entries: still one page. Two files with one
    // page id are never here: such a page is Guarded.
    bool single(Object? boxId) =>
        library.pages
            .where(
              (p) =>
                  !p.locked &&
                  !folders.hidden.contains(p.location.path) &&
                  (p.access == AiAccess.open || p.access == AiAccess.privileged && folders.chosen.containsKey(p.location.path)) &&
                  p.page.node('$boxId') != null,
            )
            .map((p) => p.id)
            .toSet()
            .length <
        2;
    bool visible(LibraryPage p) =>
        open.contains(p.location.path) && !p.locked && p.access != AiAccess.guarded && !library.isAmbiguous(p.id);
    final page = code.page;
    final reached = page != null
        ? visible(page)
        : library.binders.any((l) => open.contains(l.path) && l.binder!.id == code.binderId);
    if (!reached) return false;
    switch (tool) {
      case 'describe_code':
        // An Organize code is described only when it is given.
        return !code.organizes;
      case 'merge_requests' || 'propose_merge':
        return code.readsPages;
      case 'write_box':
        final mode = AiLinkMode.fromWire('${args['mode']}');
        return code.writesBox == args['box_id'] && single(args['box_id']) && (mode == null || code.permission!.allows(mode));
    }
    if (!code.organizes) return false;
    final pages = [
      for (final p in library.pages)
        if (p.location.binder?.id == code.binderId && visible(p)) p,
    ];
    bool there(Object? pageId, Object? boxId) {
      final none = pageId is! String || pageId.isEmpty;
      if (boxId is! String || boxId.isEmpty) return none || pages.any((p) => p.id == pageId);
      if (none && !single(boxId)) return false;
      return pages.any((p) => (none || p.id == pageId) && p.page.node(boxId) != null);
    }

    return there(args['page_id'], args['box_id']) &&
        there(args['parent_id'], null) &&
        there(args['archive_page'], null) &&
        switch (args['boxes']) {
          final List<Object?> boxes => boxes.every((b) => b is! Map || there(b['page_id'], b['box_id'])),
          _ => true,
        };
  }
}
