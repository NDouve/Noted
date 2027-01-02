// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async' show Zone;
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:noted_core/noted_core_read.dart';

import 'closed_access.dart';
import 'closed_writer.dart' show ClosedWriter;
import 'library.dart';
import 'link_client.dart';
import 'local_view.dart';
import 'running_probe.dart';
import 'tools.dart';

/// What the AI is told when Noted is running (it holds its lock) but its link
/// gave no answer. Nothing was changed.
const String notedBusyText = "Noted is running but didn't answer; try again.";

/// What the steward is told for request_writer_code while Noted is closed.
const String stewardCodesNeedRunningText =
    'This needs Noted running: codes are issued by the app. Open Noted and try again.';

/// What the holder of a genuine code is told when Noted can't use it because
/// Noted is older than what the code is kept in, or than this server.
const String olderThanBinderText = 'This Noted is older than the binder. Update Noted.';

/// What the steward is told when the app doesn't know request_writer_code.
const String stewardCodesOlderText = "Noted is older and can't issue codes at a steward's request. Update Noted.";

/// A new random session id: 32 random bytes in base64url, without padding.
/// Each server process makes one at start; the app asks the user to allow a
/// code from a session it hasn't seen.
String newSessionId() {
  final random = Random.secure();
  return base64Url.encode([for (var i = 0; i < 32; i++) random.nextInt(256)]).replaceAll('=', '');
}

/// The app name to send: the MCP client's name, then its version if it said
/// one, cut to [aiLinkMaxAppLength]. Null if there is no name.
String? appLabel(String? name, [String? version]) {
  // Control characters (newlines included) become spaces: the name is shown
  // to the user in a prompt and stored.
  final n = (name ?? '').replaceAll(RegExp(r'[\x00-\x1F\x7F-\x9F]'), ' ').trim();
  if (n.isEmpty) return null;
  final v = (version ?? '').replaceAll(RegExp(r'[\x00-\x1F\x7F-\x9F]'), ' ').trim();
  final label = v.isEmpty ? n : '$n $v';
  return label.length > aiLinkMaxAppLength ? label.substring(0, aiLinkMaxAppLength) : label;
}

/// What the AI is told for a code or alias that isn't valid. It never asks for
/// a code, and it reads the same for every cause (0272).
const String badCodeText =
    'The code or alias is not valid: it may be mistyped, revoked or expired. Ask the user to check it in Noted. '
    "Don't ask for a code in the chat.";

/// What the AI is told when a tool that needs a code got none.
String noCodeText(String tool) =>
    '$tool needs code_alias: the name the user saved a code under in Noted. Ask the user to save it there. '
    "Don't ask for a code in the chat.";

/// The zone value that says a call came with a `code_alias`: an `expired`
/// answer is then told as a bad code, so a revoked, expired and unknown alias
/// read alike.
const Object viaAliasKey = #notedViaAlias;

/// What the AI is told for a failed request.
///
/// Never includes the code. The text is this server's own for every code it
/// knows, so it reads the same however the app words it.
ToolOutput linkErrorOutput(AiLinkError e) {
  final viaAlias = Zone.current[viaAliasKey] == true;
  final text = switch (e.code) {
    AiLinkCode.notRunning => AiLinkCode.notRunning.defaultMessage,
    AiLinkCode.badCode =>
      badCodeText,
    AiLinkCode.expired when viaAlias => badCodeText,
    AiLinkCode.expired => 'The code has expired. Ask the user to extend it or issue a new one in Noted. Don\'t ask for a code in the chat.',
    AiLinkCode.notApproved when e.message == stewardCodesRefusedText => stewardCodesRefusedText,
    AiLinkCode.notApproved =>
      e.message == approveInNotedFirst ? approveInNotedFirst : "The user hasn't allowed this connection in Noted.",
    AiLinkCode.timeout =>
      'Nobody answered in Noted in time (code: timeout). Nothing was changed. You can ask again; the user may not be at the computer.',
    AiLinkCode.notPermitted => AiLinkCode.notPermitted.defaultMessage,
    AiLinkCode.wrongRole =>
      'This code does not allow that. A Reader code cannot write, and a box code reads only its own box '
          '(with read_box), not pages.',
    AiLinkCode.noBox => 'No such box, or this code does not reach it.',
    AiLinkCode.noRequest =>
      'No such merge request: it may have expired (they last 10 minutes), been withdrawn by the user, or '
          'already been answered. Call merge_requests to see what is waiting.',
    AiLinkCode.conflict when e.message == unreadableVersionText => unreadableVersionText,
    AiLinkCode.conflict => 'The box has a sync conflict in Noted and cannot be written to. Nothing was changed.',
    AiLinkCode.locked => 'The page cannot be edited right now (its binder is locked, or it is read-only). Nothing was changed.',
    AiLinkCode.notWritable when e.message == closedWritesOffText => closedWritesOffText,
    AiLinkCode.notWritable when e.message == ambiguousPageText => ambiguousPageText,
    AiLinkCode.notWritable when e.message == binderUnusableText => binderUnusableText,
    // The app answers it too (a sealed box, task 6).
    AiLinkCode.notWritable when e.message == sealedBoxText => sealedBoxText,
    AiLinkCode.notWritable => 'This box does not take writes from an AI right now. Nothing was changed.',
    // The app's own words where "nothing was changed" would be untrue.
    AiLinkCode.saveFailed when const {aiKeptText, aiReplaceUnsureText, aiEntryUnsureText, aiPublicationUnsureText}.contains(e.message) => e.message,
    AiLinkCode.saveFailed => 'Noted could not save the change. Nothing was changed.',
    // The revision in the text is the app's or the closed path's own, shown
    // only when it is a content revision (16 hex characters).
    AiLinkCode.stale => aiStaleText(aiStaleRevisionIn(e.message)),
    AiLinkCode.notSupported when e.message == olderThanBinderText => olderThanBinderText,
    AiLinkCode.notSupported when e.message == aiEntryNotSupportedText => aiEntryNotSupportedText,
    AiLinkCode.notSupported when e.message == localGrantsNotSupportedText => localGrantsNotSupportedText,
    AiLinkCode.notSupported => AiLinkCode.notSupported.defaultMessage,
    AiLinkCode.busy when e.message == notedBusyText => notedBusyText,
    AiLinkCode.busy when e.message == localGrantsChangedText => localGrantsChangedText,
    AiLinkCode.busy when e.message == aiEntryLogText => aiEntryLogText,
    AiLinkCode.busy when e.message == aiEntryOpenNotedText => aiEntryOpenNotedText,
    // Ask before each write: a retry the app can't settle is not asked about,
    // and the AI is told the first try may have landed.
    AiLinkCode.busy when e.message == aiEntryUnsureText => aiEntryUnsureText,
    AiLinkCode.busy when e.message == aiAskChangedText => aiAskChangedText,
    AiLinkCode.busy when e.message == aiPageAboveUnreadableText => aiPageAboveUnreadableText,
    AiLinkCode.busy when e.message == storeUnreadableText => storeUnreadableText,
    AiLinkCode.busy when e.message == lockUnusableText => lockUnusableText,
    AiLinkCode.busy when e.message == openNotedOnceText => openNotedOnceText,
    AiLinkCode.busy when e.message == aiPublicationUnsureText => aiPublicationUnsureText,
    AiLinkCode.busy =>
      'Noted is busy (it may still be starting, or cannot read its codes for a moment). Nothing was changed. Try again in a moment.',
    AiLinkCode.badRequest => e.message,
    AiLinkCode.unknown => '${e.message} (${e.wireCode})',
  };
  return (text: text, isError: true);
}

/// Whether the write behind [e] may have happened all the same (0305): the app
/// couldn't confirm it, or its answer is missing or not one this server knows.
/// A `save_failed` counts whatever its words: an app says it both of a change
/// that is kept or unconfirmed and of one that isn't.
bool _uncertainWrite(AiLinkError e) => switch (e.code) {
  AiLinkCode.saveFailed => true,
  AiLinkCode.busy => e.message == aiPublicationUnsureText,
  AiLinkCode.unknown => e.wireCode != AiLinkClient.otherVersion.wireCode, // nothing was sent
  _ => false,
};

/// Whether [e] leaves open what became of the write: as [_uncertainWrite], but a
/// `save_failed` in words of its own that don't say so gives the reason.
bool _unsaidWrite(AiLinkError e) => e.code == AiLinkCode.saveFailed
    ? {e.code.defaultMessage, aiReplaceUnsureText, aiEntryUnsureText, aiPublicationUnsureText}.contains(e.message)
    : _uncertainWrite(e);

/// The tools of the MCP server for one server process: each call reads the
/// saved files afresh, and a call with a code asks the running app first
/// ([AiLinkClient]).
///
/// - No code: Open pages only, read from saved files; works with Noted
///   closed.
/// - A page or binder code: the app answers with the Privileged pages the
///   code covers; the Open pages stay readable too.
/// - A box code: the app answers with that one box. Nothing about its page
///   (title, id, siblings) is in the output.
/// - A write always needs a code and the app.
///
/// Every answer is built here from saved files, never from the live screen
/// (invariant 4); the app only decides who may read what.
final class NotedToolbox {
  NotedToolbox(
    this.dataDir, {
    String? session,
    this.app,
    this.connectTimeout,
    this.greetingTimeout,
    this.responseTimeout,
    this.beforeClosedReplace,
    this.beforeClosedRead,
    this.beforeClosedHold,
    this.closedRolloverSeam,
    this.beforeClosedRecheck,
    this.closedHoldLimit,
    this.closedClock,
    this.onLinkSend,
    this.linkRetryDelay = const Duration(seconds: 1),
    this.boxDecode = decodeBoxData,
  }) : session = session ?? newSessionId();

  /// How box data is decoded (a test counts the calls).
  final BoxDecode boxDecode;

  /// Test hook: see [ClosedAccess.beforeReplace].
  final Future<void> Function(int attempt)? beforeClosedReplace;

  /// Test hook: see [ClosedAccess.beforeRead].
  final Future<void> Function(int attempt)? beforeClosedRead;

  /// Test hook: see [ClosedAccess.beforeHold].
  final Future<void> Function(int attempt)? beforeClosedHold;

  /// Test hook: see [ClosedAccess.rolloverSeam].
  final Future<void> Function(String step, ClosedWriter writer)? closedRolloverSeam;

  /// Test seam: the clock of the closed-app checks (default: the real one).
  final DateTime Function()? closedClock;

  /// Test hook: see [ClosedAccess.beforeRecheck].
  final Future<void> Function(int attempt)? beforeClosedRecheck;

  /// The limit on a closed write's hold of the running lock (default [defaultClosedHoldLimit]).
  final Duration? closedHoldLimit;

  /// Test hook: called with the number of each send of a write over the link.
  final void Function(int n)? onLinkSend;

  /// How long a write waits before it sends once more when the link isn't up
  /// yet (Noted holds its lock, but its link isn't bound).
  final Duration linkRetryDelay;

  final Directory dataDir;

  /// This process's random session id.
  final String session;

  /// The MCP client's name (and version), known after `initialize`.
  String? app;

  final Duration? connectTimeout;
  final Duration? greetingTimeout;
  final Duration? responseTimeout;

  AiLinkClient get _client => AiLinkClient(
    dataDir,
    session: session,
    app: app,
    connectTimeout: connectTimeout ?? const Duration(seconds: 2),
    greetingTimeout: greetingTimeout ?? const Duration(seconds: 2),
    responseTimeout: responseTimeout ?? const Duration(seconds: 55),
    onProved: (older) => _appOlder = older,
  );

  // Whether the last app that proved itself is older than this server.
  bool _appOlder = false;

  // The app's or the saved files' answer [r] to a call with [code], told as
  // [olderThanBinderText] where that is why it was refused. Only the holder of
  // the code's key is told ([NewerRecords.keyProof]): of a record this build
  // can't use, or, when an app older than this server says bad_code, of one of
  // the kind a current app takes for this call ([aiCodes], [stewardCodes]),
  // approved or not. Every other answer is [r] itself.
  Future<AiLinkResponse> _told(String code, AiLinkResponse r, {required bool byApp, bool aiCodes = false, bool stewardCodes = false}) async {
    if (r is! AiLinkError || !_refusedCode.contains(r.code)) return r;
    final proof = await quietAccess.keyProof(code);
    if (proof == null) return r;
    final older =
        proof.newer || byApp && _appOlder && r.code == AiLinkCode.badCode && (aiCodes && proof.ai || stewardCodes && proof.steward);
    return older ? AiLinkError(AiLinkCode.notSupported, olderThanBinderText) : r;
  }

  // The refusals a record this build can't read may end in: not found, not
  // approved (the app asks about it, or nobody answers) and no role.
  static const Set<AiLinkCode> _refusedCode = {
    AiLinkCode.badCode,
    AiLinkCode.notApproved,
    AiLinkCode.wrongRole,
    AiLinkCode.timeout,
  };

  /// Whether Noted is running: it holds its lock, or (defence in depth) the
  /// lock says closed but its link answers as a running Noted (0225).
  /// Only then is the link used; otherwise the server works closed.
  Future<bool> _running() async => await isNotedRunning(dataDir) || await _client.greets();

  /// The saved codes, looked at without a call: nothing is logged or written.
  ClosedAccess get quietAccess => ClosedAccess(dataDir, clock: closedClock, decode: boxDecode, quiet: true);

  ClosedAccess get _closed => ClosedAccess(
    dataDir,
    app: app,
    clock: closedClock,
    beforeReplace: beforeClosedReplace,
    beforeRead: beforeClosedRead,
    beforeHold: beforeClosedHold,
    beforeRecheck: beforeClosedRecheck,
    holdLimit: closedHoldLimit ?? defaultClosedHoldLimit,
    greets: () => _client.greets(),
    decode: boxDecode,
    grantsStand: LocalCall.current?.grantsStandNow,
  )..rolloverSeam = closedRolloverSeam;

  // Why Noted counts as running for a write: its lock is held (or can't be used), or
  // its link greets. Null: closed.
  Future<LockClass?> _runningClass() async {
    final hold = await LockGate.instance.take(dataDir);
    final c = hold.lockClass;
    await hold.release();
    if (c == LockClass.running || c == LockClass.unusable) return c;
    return await _client.greets() ? LockClass.running : null;
  }

  // Sends a write over the link. If no link answers (the app holds the lock but
  // hasn't bound it yet), waits [linkRetryDelay] and sends once more; then it
  // is busy, and never written around.
  Future<AiLinkResponse> _sendWrite(AiLinkRequest request, LockClass why) async {
    var n = 0;
    Future<AiLinkResponse> send() {
      onLinkSend?.call(++n);
      return _client.send(request);
    }

    var r = await send();
    if (r is AiLinkError && r.code == AiLinkCode.notRunning) {
      await Future<void>.delayed(linkRetryDelay);
      r = await send();
    }
    if (r is AiLinkError && r.code == AiLinkCode.notRunning) {
      return AiLinkError(AiLinkCode.busy, why == LockClass.unusable ? lockUnusableText : notedBusyText);
    }
    return r;
  }

  /// While Noted holds its lock it is running: if its link doesn't answer
  /// (a busy listener, a slow greeting), the answer is "busy", and the server
  /// never falls back to reading codes or writing files itself.
  static AiLinkResponse _ifNoAnswer(AiLinkResponse r) =>
      r is AiLinkError && r.code == AiLinkCode.notRunning ? AiLinkError(AiLinkCode.busy, notedBusyText) : r;

  static ToolOutput _error(String text) => (text: text, isError: true);

  static final ToolOutput _badCode = linkErrorOutput(AiLinkError(AiLinkCode.badCode));

  /// [code] trimmed, or null if the AI gave none (an empty string is none).
  static String? _clean(String? code) {
    final c = code?.trim();
    return c == null || c.isEmpty ? null : c;
  }

  // The saved pages, without the binders that don't exist for this call.
  Future<NotedLibrary> _load() async {
    final library = await NotedLibrary.load(dataDir);
    return await LocalCall.current?.visible(library) ?? library;
  }

  // What the app or the saved files say when a Reader code isn't good (any more).
  static const Set<AiLinkCode> _refusals = {
    AiLinkCode.badCode,
    AiLinkCode.expired,
    AiLinkCode.notApproved,
    AiLinkCode.wrongRole,
    AiLinkCode.noBox,
  };

  // The tools of a read without a code: the Open pages, and the Privileged pages
  // of the binders the user chose that [wanted] asks for. Behind each such binder
  // is a Reader code that setup made, checked and logged as one the AI gives. A
  // refused one leaves the Open pages; a running Noted that doesn't answer gives
  // the error a call with a code gets. That is the [ToolOutput].
  Future<Object> _uncoded(AiLinkAction action, String? target, [bool Function(LibraryPage p)? wanted]) async {
    var library = await _load();
    final call = LocalCall.current;
    if (call == null || call.view.chosen.isEmpty) return NotedTools(library, decode: boxDecode);
    final chosen = (await call.view.foldersOf(library)).chosen;
    final asked = {
      for (final p in library.pages)
        if (chosen.containsKey(p.location.path) && p.access == AiAccess.privileged && !p.locked && (wanted == null || wanted(p)))
          p.location.path,
    };
    for (final path in asked) {
      final e = await _askReader(call, path, chosen[path]!, action, target);
      if (e != null) return linkErrorOutput(e);
    }
    // The pages as they are after the answer, which may have waited for the user.
    if (asked.isNotEmpty) library = await _load();
    return NotedTools(library, granted: call.granted(library), decode: boxDecode);
  }

  // Asks for the pages of the chosen folder [path] with the Reader code of its
  // [grant]. Not null: a running Noted that didn't answer.
  Future<AiLinkError?> _askReader(LocalCall call, String path, LocalGrant grant, AiLinkAction action, String? target) async {
    final code = await call.readerOf(grant);
    if (code == null) return null;
    final (response, byApp) = await _ask(code, action, target);
    switch (response) {
      case AiLinkGranted(grant: AiLinkPagesGrant(:final pages)):
        call.given[path] = pages.toSet();
        call.readers[grant.readerAlias] = (code: code, byApp: byApp);
      case AiLinkError() when byApp && !_refusals.contains(response.code) && response.message != olderThanBinderText:
        return response;
      default:
    }
    return null;
  }

  // The answer of [run] to a read without a code ([_uncoded]). What it links to
  // follows the same grants: where a link led to a Privileged page of a chosen
  // binder that wasn't asked for, that one is asked for too, and it is run again.
  Future<ToolOutput> _withoutCode(
    AiLinkAction action,
    String? target,
    bool Function(LibraryPage p)? wanted,
    ToolOutput Function(NotedTools tools) run,
  ) async {
    final tools = await _uncoded(action, target, wanted);
    if (tools is! NotedTools) return tools as ToolOutput;
    final out = run(tools);
    final call = LocalCall.current;
    if (call == null || call.view.chosen.isEmpty || tools.hiddenLinks.isEmpty) return out;
    final chosen = (await call.view.foldersOf(tools.library)).chosen;
    final before = call.given.length;
    for (final pages in tools.hiddenLinks) {
      if (!pages.every((p) => chosen.containsKey(p.location.path))) continue;
      for (final p in pages) {
        final path = p.location.path;
        if (call.given.containsKey(path)) continue;
        // A refused code leaves the link out. No answer is told, as in [_uncoded]:
        // an answer without the link would look complete.
        final e = await _askReader(call, path, chosen[path]!, AiLinkAction.readPage, p.id);
        if (e != null) return linkErrorOutput(e);
      }
    }
    if (call.given.length == before) return out;
    final library = await _load();
    return run(NotedTools(library, granted: call.granted(library), decode: boxDecode));
  }

  // ---------------------------------------------------------------------------
  // reads

  Future<ToolOutput> listPages({String? code}) =>
      _pageTool(code, AiLinkAction.listPages, null, (tools) => tools.listPages());

  Future<ToolOutput> readPage(String pageId, {String? code}) =>
      _pageTool(code, AiLinkAction.readPage, pageId, (tools) => tools.readPage(pageId));

  /// A query that is refused asks for no grant, so none is logged.
  Future<ToolOutput> search(String query, {String? code}) async {
    final (parsed, refusal) = NotedTools.parseSearch(query);
    if (parsed == null) return _error(refusal!);
    return _pageTool(code, AiLinkAction.search, query, (tools) => tools.searchParsed(query, parsed));
  }

  /// [pageId] narrows a read of an Open or granted page (box ids are only
  /// unique per page); a box code ignores it. [range] is a part of a Sheet box;
  /// one that can't be any asks for no grant, so none is logged.
  Future<ToolOutput> readBox(String boxId, {String? code, String? pageId, String? range}) async {
    if (NotedTools.rangeRefusal(range) case final refusal?) return _error(refusal);
    final c = _clean(code);
    if (c == null) {
      final onPage = pageId == null || pageId.isEmpty ? null : pageId;
      return _withoutCode(
        AiLinkAction.readBox,
        boxId,
        (p) => (onPage == null || p.id == onPage) && p.page.node(boxId) != null,
        (tools) => tools.readBox(boxId, pageId: pageId, range: range),
      );
    }
    final grant = await _grant(c, AiLinkAction.readBox, boxId);
    if (grant is ToolOutput) return grant;
    switch (grant) {
      case AiLinkBoxGrant():
        // The app granted one box; it must be the one asked for.
        if (grant.box != boxId) return _error(noSuchBox(boxId));
        return NotedTools(await _load(), openPages: false, decode: boxDecode).readGrantedBox(grant, range: range);
      case AiLinkPagesGrant():
        return NotedTools(await _load(), granted: grant.pages.toSet(), decode: boxDecode).readBox(boxId, pageId: pageId, range: range);
      default:
        return _error("Noted's answer wasn't understood.");
    }
  }

  Future<ToolOutput> _pageTool(
    String? code,
    AiLinkAction action,
    String? target,
    ToolOutput Function(NotedTools tools) run,
  ) async {
    final c = _clean(code);
    if (c == null) {
      return _withoutCode(action, target, action == AiLinkAction.readPage ? (p) => p.id == target : null, run);
    }
    final grant = await _grant(c, action, target);
    if (grant is ToolOutput) return grant;
    switch (grant) {
      case AiLinkPagesGrant():
        return run(NotedTools(await _load(), granted: grant.pages.toSet(), decode: boxDecode));
      case AiLinkBoxGrant():
        // A box code is for one box, not pages.
        return linkErrorOutput(AiLinkError(AiLinkCode.wrongRole));
      default:
        return _error("Noted's answer wasn't understood.");
    }
  }

  /// Asks the app for a grant: an [AiLinkGrant], or the [ToolOutput] error to
  /// return (a malformed code never reaches the app).
  Future<Object> _grant(String code, AiLinkAction action, String? target) async {
    if (parseAiToken(code) == null) return _badCode;
    final (response, _) = await _ask(code, action, target);
    return switch (response) {
      AiLinkGranted(:final grant) => grant,
      AiLinkError() => linkErrorOutput(response),
      _ => _error("Noted's answer wasn't understood."),
    };
  }

  // The running app's answer, or with Noted closed the saved files'.
  Future<(AiLinkResponse, bool byApp)> _ask(String code, AiLinkAction action, String? target) async {
    final byApp = await _running();
    final response = byApp
        ? _ifNoAnswer(await _client.send(AiLinkAccess(code: code, session: session, app: app, action: action, target: target)))
        : await _closed.grant(code, action, target: target);
    return (await _told(code, response, byApp: byApp, aiCodes: true, stewardCodes: true), byApp);
  }

  // ---------------------------------------------------------------------------
  // arguments

  /// What a call of [tool] with a good code answers when [args] can't be used
  /// whatever is saved, or null.
  static ToolOutput? refusedArguments(String tool, Map<String, Object?> args) {
    String text(String name) => args[name] is String ? args[name]! as String : '';
    String? optional(String name) => args[name] is String ? args[name]! as String : null;
    switch (tool) {
      case 'search':
        final refusal = NotedTools.parseSearch(text('query')).$2;
        return refusal == null ? null : _error(refusal);
      case 'read_box':
        final refusal = NotedTools.rangeRefusal(optional('range'));
        return refusal == null ? null : _error(refusal);
      case 'write_box':
        return _writeRefused(text('box_id'), text('mode'), optional('expect_revision'), optional('entry_id'));
      case 'propose_merge':
        return _mergeRefused(text('request_id'));
      default:
        return _stewardRefused(tool, args);
    }
  }

  static ToolOutput? _writeRefused(String boxId, String mode, String? expectRevision, String? entryId) {
    final m = AiLinkMode.fromWire(mode);
    if (m == null) return _error('mode must be "append", "replace_ai" or "replace".');
    if (boxId.isEmpty) return _error('box_id is required.');
    if (expectRevision != null && !RegExp(r'^[0-9a-f]{16}$').hasMatch(expectRevision.trim())) {
      return _error('expect_revision must be a revision from a read (16 hex characters).');
    }
    if (entryId != null) {
      if (!isAiEntryId(entryId)) return _error(aiEntryIdText);
      if (m != AiLinkMode.append) return _error(aiEntryAppendOnlyText);
    }
    return null;
  }

  static ToolOutput? _mergeRefused(String requestId) =>
      requestId.trim().isEmpty ? _error('request_id is required (from merge_requests).') : null;

  static ToolOutput? _stewardRefused(String op, Map<String, Object?> args) {
    if (op == 'create_box') {
      final type = args['type'];
      // An AI box starts empty and is never written by a steward.
      if (type == 'ai' && (args['content'] != null || args['ops'] != null || args['view'] != null)) {
        return linkErrorOutput(AiLinkError(AiLinkCode.badRequest, stewardAiStartsEmptyText));
      }
      if (type != null && type != 'note' && type != 'flow' && type != 'ai') return _error('type must be "note", "flow" or "ai".');
    }
    if (args['label'] != null && _labelOps.contains(op) && !stewardLabelArg(args['label']).ok) return _error(stewardLabelArgText);
    if (op == 'edit_box') {
      final expect = args[stewardExpectRevisionKey];
      final replace = args['mode'] == 'replace' && !args.containsKey('ops');
      if (expect != null && (expect is! String || replace && !RegExp(r'^[0-9a-f]{16}$').hasMatch(expect.trim()))) {
        return _error('expect_revision must be a revision from a read (16 hex characters).');
      }
      if (expect != null && args['label'] != null) return _error(stewardLabelWithRevisionText);
      if (replace && args['content'] is! String) return _error(stewardReplaceNeedsContentText);
    }
    return null;
  }

  // ---------------------------------------------------------------------------
  // write_box and describe_code

  /// Asks the app to write [content] (markdown) to the AI box [boxId] with
  /// the Writer [code]. [expectRevision] (a `revision` from a read) makes a
  /// write, an append too, refuse as `stale` when the box has changed since.
  /// [entryId] (an append only) is the AI's own id for the entry:
  /// sent again, it is not written twice.
  Future<ToolOutput> writeBox({
    required String boxId,
    required String? code,
    required String mode,
    required String content,
    String? expectRevision,
    String? entryId,
  }) async {
    final c = _clean(code);
    if (c == null) {
      return _error(
        noCodeText('write_box'),
      );
    }
    if (parseAiToken(c) == null) return _badCode;
    if (_writeRefused(boxId, mode, expectRevision, entryId) case final refused?) return refused;
    final m = AiLinkMode.fromWire(mode)!;
    final expect = expectRevision?.trim();
    final request = AiLinkWriteBox(
      code: c,
      session: session,
      app: app,
      grants: LocalCall.current?.grantsRevision,
      grantsFolder: LocalCall.current?.grantsFolder,
      box: boxId,
      mode: m,
      content: content,
      expectRevision: expect,
      entryId: entryId,
    );
    // Noted's lock is held, or its link greets: the write goes to the app. Else the
    // server writes it itself, under its own hold of the lock, which can find
    // Noted running after all ('runningNow').
    final running = await _runningClass();
    var byApp = running != null;
    AiLinkResponse response;
    if (running != null) {
      response = await _sendWrite(request, running);
    } else {
      final r = await _closed.write(
        token: c,
        boxId: boxId,
        mode: m,
        content: content,
        expectRevision: expect,
        entryId: entryId,
      );
      byApp = r.runningNow != null;
      response = byApp ? await _sendWrite(request, r.runningNow!) : r.response!;
    }
    response = await _told(c, response, byApp: byApp, aiCodes: true);
    return switch (response) {
      AiLinkWritten(duplicate: true, :final revision) => (
        text: 'Already written.${revision == null ? '' : ' revision: $revision'}',
        isError: false,
      ),
      AiLinkWritten(:final box, :final rolloverDue, :final revision) => (
        text:
            (rolloverDue ? 'Written to box $box. rollover_due: it is over its size limit, so a steward can roll it over.' : 'Written to box $box.') +
            (revision == null ? '' : ' revision: $revision'),
        isError: false,
      ),
      AiLinkError() => linkErrorOutput(response),
      _ => _error("Noted's answer wasn't understood."),
    };
  }

  // ---------------------------------------------------------------------------
  // the steward (0239)

  /// A steward tool [op] (one of [aiLinkStewardOps]) with the Organize code
  /// [code]. While Noted runs it decides and writes through its normal path; a
  /// read it grants is built here from the saved files. While Noted is closed
  /// the server checks the code itself and, for a write, writes under its hold
  /// of the running lock (0241).
  Future<ToolOutput> steward(String op, {required String? code, Map<String, Object?> args = const {}}) async {
    final c = _clean(code);
    if (c == null) return op == 'list_binder' ? _listChosen() : _error(noCodeText('The steward tools'));
    if (parseAiToken(c) == null) return _badCode;
    if (!aiLinkStewardOps.contains(op)) return _error('Unknown steward tool.');
    if (_stewardRefused(op, args) case final refused?) return refused;
    // Only a note box's replace is made over a revision; elsewhere the key says
    // nothing and isn't sent on (unlike write_box, a steward's append is not conditional).
    if (args.containsKey(stewardExpectRevisionKey)) {
      final expect = args[stewardExpectRevisionKey];
      args = {...args}..remove(stewardExpectRevisionKey);
      if (op == 'edit_box' && args['mode'] == 'replace' && !args.containsKey('ops') && expect is String) {
        args[stewardExpectRevisionKey] = expect.trim();
      }
    }
    // A flow box's create and edit go as their own link ops, so an older app
    // refuses them instead of making or writing a note box.
    if (op == 'create_box' && args['type'] == 'flow') op = 'create_flow_box';
    // An AI box's create is its own op too.
    if (op == 'create_box' && args['type'] == 'ai') op = 'create_ai_box';
    if (op == 'edit_box' && args.containsKey('ops')) op = 'edit_flow_box';
    // A label (task 6) goes with create_box, edit_box and edit_flow_box, and
    // needs Organize in the box. An edit_box with a label and nothing to write
    // only labels. (request_writer_code's `label` is the code's, not a box
    // label.)
    final hasLabel = args['label'] != null && _labelOps.contains(op);
    if (hasLabel && op == 'edit_box' && !args.containsKey('content') && !args.containsKey('mode')) op = 'set_box_label';
    final running = await _runningClass();
    // Codes are issued by the app, after the user allows it there: with Noted
    // closed nothing is read, logged or written, and the closed path is never
    // asked (invariant 4: this server mints no codes).
    if (running == null && op == 'request_writer_code') return _error(stewardCodesNeedRunningText);
    // An edit with a label that goes to the app: the label first
    // ([_stewardCall]), so a refused label (no Organize, an older app) writes
    // no content either. A replace is the other way round.
    var (:response, :viaApp, :labelRefused, :labelledFirst) = await _stewardCall(c, op, args, running);
    response = await _told(c, _unexpire(response), byApp: viaApp, stewardCodes: true);
    if (labelRefused) {
      final e = response as AiLinkError;
      if (_isUnknownOp(e)) return _error(stewardLabelsOlderText);
      if (_uncertainWrite(e)) return _error('The label may have been saved. The content wasn\'t written. Read the box before retrying.');
      if (e.message != e.code.defaultMessage && e.code != AiLinkCode.notApproved) return _error(e.message);
      return linkErrorOutput(e);
    }
    if (labelledFirst && response is AiLinkError) {
      final e = response;
      if (_uncertainWrite(e)) return _error('The label was set. The content may have been saved. Read the box before retrying.');
      final why = e.message != e.code.defaultMessage && e.code != AiLinkCode.notApproved ? e.message : linkErrorOutput(e).text;
      return _error('The label was set; the content wasn\'t written. $why');
    }
    // A replace went before its label, which is only sent once the content is known to be written.
    final unlabelled = hasLabel && viaApp && !labelledFirst && op == 'edit_box' && response is! AiLinkStewardDone;
    if (unlabelled && response is AiLinkError && _unsaidWrite(response)) {
      return _error('The label wasn\'t set. The content may have been saved. Read the box before retrying.');
    }
    // A read the app granted: built from the saved files here (invariant 4).
    if (viaApp && response is AiLinkStewardDone && response.result['granted'] == true) {
      response = await _closed.stewardReadGranted(c, op, args);
      // The app took a code the saved files don't give here: it is the newer
      // one, so the server is the old part. Told to a key holder only.
      if (response case AiLinkError(code: AiLinkCode.badCode) when (await quietAccess.keyProof(c))?.newer ?? false) {
        response = AiLinkError(AiLinkCode.notWritable, stewardNeedsUpdateText);
      }
    }
    // The app took the create or the edit without the label: the label is its
    // own op (set_box_label), which an older app refuses. Closed, the server
    // wrote the label in the same write.
    if (hasLabel && viaApp && !labelledFirst && op != 'set_box_label' && response is AiLinkStewardDone) {
      final boxId = op.startsWith('create_') ? response.result['box'] : args['box_id'];
      final pageId = response.result['page'] ?? args['page_id'];
      final labelArgs = {'page_id': pageId, 'box_id': boxId, 'label': args['label']};
      final labelled = await _stewardCall(c, 'set_box_label', labelArgs, await _runningClass());
      final labelResponse = _unexpire(labelled.response);
      if (labelResponse is AiLinkError) {
        final e = labelResponse;
        final labelOlder = labelled.viaApp && _isUnknownOp(e);
        final done = const JsonEncoder.withIndent('  ').convert(response.result);
        final what = op.startsWith('create_') ? 'box was created' : 'box was written';
        if (!labelOlder && _uncertainWrite(e)) return _error('$done\nThe $what. Its label may have been saved. Read the box before retrying.');
        final why = labelOlder ? stewardLabelsOlderText : (e.message != e.code.defaultMessage ? e.message : linkErrorOutput(e).text);
        return _error('$done\nThe $what without its label. $why');
      }
    }
    // A `move_box` with `area` that the app answered without placing the box
    // in the layout: an app before `set_page_layout` ignores `area` or asks for
    // `x` and `y`. Only a box the saved file holds without a well-formed layout
    // on a managed page is held to it: an older app moving a layout box answers
    // without `area` and is not older; on another page the app takes `x` and `y`
    // and `area` places nothing.
    if (op == 'move_box' && viaApp && args['area'] != null) {
      final unplaced = switch (response) {
        AiLinkStewardDone(:final result) => result['area'] == null,
        AiLinkError(code: AiLinkCode.badRequest) => response.message == stewardMoveNeedsXyOlderText,
        _ => false,
      };
      if (unplaced && await _boxIsHeld(args['page_id'], args['box_id'])) return _error(stewardPlaceOlderText);
    }
    final out = switch (response) {
      AiLinkStewardDone(:final result) => (text: const JsonEncoder.withIndent('  ').convert(result), isError: false),
      // Only the answer to an op the app doesn't know means it is older.
      AiLinkError(code: AiLinkCode.badRequest) when viaApp && _isUnknownOp(response) => _error(
        op == 'set_page_layout'
            ? stewardLayoutOlderText
            : op == 'request_writer_code'
            ? stewardCodesOlderText
            : op == 'set_box_label'
            ? stewardLabelsOlderText
            : op == 'create_ai_box'
            ? 'Noted is older than its AI server and can\'t create AI boxes at a steward\'s request. Update Noted.'
            : op == 'rollover_box'
            ? 'Noted is older than its AI server and can\'t roll over boxes. Update Noted.'
            : op.endsWith('_flow_box')
            ? 'Noted is older than its AI server and can\'t take flow box writes. Update Noted.'
            : 'Noted is older than its AI server and has no steward tools. Update Noted.',
      ),
      AiLinkError() when response.message != response.code.defaultMessage && response.code != AiLinkCode.notApproved => _error(
        response.message,
      ),
      AiLinkError() => linkErrorOutput(response),
      _ => _error("Noted's answer wasn't understood."),
    };
    return unlabelled ? _error('${out.text} The label wasn\'t set.') : out;
  }

  // `list_binder` without a code: the visible pages of the chosen binders.
  Future<ToolOutput> _listChosen() async {
    final view = LocalCall.current?.view;
    if (view == null || view.chosen.isEmpty) return _error(noCodeText('The steward tools'));
    final tools = await _uncoded(AiLinkAction.listPages, null);
    if (tools is! NotedTools) return tools as ToolOutput;
    final chosen = (await view.foldersOf(tools.library)).chosen;
    return chosen.isEmpty ? _error(noCodeText('The steward tools')) : tools.listBinders(chosen.keys.toSet());
  }

  // A call that came with an alias never says "expired": that read the same
  // as a revoked or unknown alias (0272). A code used directly keeps it.
  static AiLinkResponse _unexpire(AiLinkResponse r) =>
      Zone.current[viaAliasKey] == true && r is AiLinkError && r.code == AiLinkCode.expired ? AiLinkError(AiLinkCode.badCode) : r;

  // The steward ops that take a box label.
  static const Set<String> _labelOps = {'create_box', 'create_flow_box', 'create_ai_box', 'edit_box', 'edit_flow_box'};

  // The app's answer to a steward op it doesn't know: an app older than this
  // server.
  static bool _isUnknownOp(AiLinkError e) =>
      e.code == AiLinkCode.badRequest && (e.message == aiLinkStewardOpUnknownText || e.message == e.code.defaultMessage);

  // Whether the saved file holds box [boxId] on a managed page [id] without a
  // well-formed layout: the box `area` brings into the layout.
  Future<bool> _boxIsHeld(Object? id, Object? boxId) async {
    if (id is! String || boxId is! String) return false;
    final page = (await _load()).page(id);
    if (page == null || !page.page.meta.isManaged) return false;
    for (final n in page.page.nodes) {
      if (n is BoxRecord && n.id == boxId) return n.layout == null;
    }
    return false;
  }

  // Sends the steward op [op] to the running app ([running] known), or
  // decides it on the saved files while Noted is closed. The app never gets
  // the `label` argument: it gets the label as its own op, set_box_label.
  //
  // An edit with a label that goes to the app, whether Noted ran at the start
  // or turned up in the closed path's fallback, sends set_box_label first, so
  // a refused label writes no content: [labelRefused] says the response is
  // that refusal, [labelledFirst] that the label was set before the edit. A
  // replace goes before its label: the app may refuse it for a revision that is
  // missing, and then nothing is to be written (0340).
  Future<({AiLinkResponse response, bool viaApp, bool labelRefused, bool labelledFirst})> _stewardCall(
    String code,
    String op,
    Map<String, Object?> args,
    LockClass? running,
  ) async {
    final appArgs = !_labelOps.contains(op) ? args : {for (final e in args.entries) if (e.key != 'label') e.key: e.value};
    AiLinkSteward asked(String op, Map<String, Object?> args) => AiLinkSteward(
      code: code,
      session: session,
      app: app,
      grants: LocalCall.current?.grantsRevision,
      grantsFolder: LocalCall.current?.grantsFolder,
      stewardOp: op,
      args: args,
    );
    final request = asked(op, appArgs);
    final labelFirst = args['label'] != null && (op == 'edit_box' && args['mode'] != 'replace' || op == 'edit_flow_box');
    Future<({AiLinkResponse response, bool viaApp, bool labelRefused, bool labelledFirst})> toApp(LockClass r) async {
      if (labelFirst) {
        final labelArgs = {'page_id': args['page_id'], 'box_id': args['box_id'], 'label': args['label']};
        final first = await _sendWrite(asked('set_box_label', labelArgs), r);
        if (first is AiLinkError) return (response: first, viaApp: true, labelRefused: true, labelledFirst: false);
      }
      return (response: await _sendWrite(request, r), viaApp: true, labelRefused: false, labelledFirst: labelFirst);
    }

    if (running != null) return toApp(running);
    final r = await _closed.steward(code, op, args);
    if (r.runningNow != null) return toApp(r.runningNow!);
    final response = r.response!;
    return (
      response: r.copyMade && response is AiLinkError ? _withCopy(response) : response,
      viaApp: false,
      labelRefused: false,
      labelledFirst: false,
    );
  }

  // The refusal [e] of a rollover whose archive copy was made or found, in the
  // words of [aiRolloverStoppedText]. As `busy`, whose own message is told
  // whatever [e]'s code was; an expired code reads as [_unexpire] has it.
  static AiLinkError _withCopy(AiLinkError e) {
    final told = _unexpire(e) as AiLinkError;
    final own = told.message != told.code.defaultMessage && told.code != AiLinkCode.notApproved;
    return AiLinkError(AiLinkCode.busy, aiRolloverStoppedText(own ? told.message : linkErrorOutput(told).text));
  }

  // ---------------------------------------------------------------------------
  // merge_requests and propose_merge (run 2026-11-01-04)

  /// The sync-conflict merges the user asked the page AI for that [code]
  /// reaches, as JSON. Needs Noted running: the requests exist only in the
  /// app, which builds the two versions from the saved page file.
  Future<ToolOutput> mergeRequests(String? code) async {
    final c = _clean(code);
    if (c == null || parseAiToken(c) == null) return _badCode;
    if (!await _running()) return linkErrorOutput(AiLinkClient.notRunning);
    final answer = _ifNoAnswer(await _client.send(AiLinkMergeRequests(code: c, session: session, app: app)));
    final response = await _told(c, answer, byApp: true);
    return switch (response) {
      AiLinkMerges(:final items) when items.isEmpty => (
        text: 'No merge requests are waiting for this code. The user asks for one in Noted, from a sync conflict.',
        isError: false,
      ),
      AiLinkMerges(:final items) => await _mergeOutput(items),
      AiLinkError() => linkErrorOutput(response),
      _ => _error("Noted's answer wasn't understood."),
    };
  }

  // The app granted these requests (it checked the code and that the pages
  // are readable). The content comes from here: the saved page file's
  // conflict record, rendered by the same code as read_box, which re-checks
  // each page's access in the saved settings. A request this server can't
  // show is listed as unavailable, never dropped.
  Future<ToolOutput> _mergeOutput(List<AiLinkMergeItem> items) async {
    final tools = NotedTools(await _load(), granted: {for (final i in items) i.page}, decode: boxDecode);
    Map<String, Object?> label(AiLinkMergeVersion v) => {'device': v.device, 'at': v.at};
    final out = <Map<String, Object?>>[];
    for (final i in items) {
      final v = tools.conflictVersions(i.page, i.box);
      out.add({
        'id': i.id,
        'page': i.page,
        'box': i.box,
        'type': i.type,
        if (v == null)
          'unavailable':
              'These versions cannot be shown (the page is not readable by an AI, the box is encrypted, '
              'its box type is not allowed on the page, a version is too large, or the conflict has been settled).'
        else ...{
          'mine': {...label(i.mine), 'markdown': v.mine},
          'theirs': {...label(i.theirs), 'markdown': v.theirs},
        },
      });
    }
    return (text: const JsonEncoder.withIndent('  ').convert({'requests': out}), isError: false);
  }

  /// Sends the merged markdown for the request [requestId]. The user decides
  /// in Noted; nothing changes until they accept.
  Future<ToolOutput> proposeMerge({
    required String? code,
    required String requestId,
    required String content,
  }) async {
    final c = _clean(code);
    if (c == null || parseAiToken(c) == null) return _badCode;
    if (_mergeRefused(requestId) case final refused?) return refused;
    if (!await _running()) return linkErrorOutput(AiLinkClient.notRunning);
    final answer = _ifNoAnswer(
      await _client.send(
        AiLinkProposeMerge(
          code: c,
          session: session,
          app: app,
          grants: LocalCall.current?.grantsRevision,
          grantsFolder: LocalCall.current?.grantsFolder,
          request: requestId.trim(),
          content: content,
        ),
      ),
    );
    final response = await _told(c, answer, byApp: true);
    return switch (response) {
      AiLinkProposed() => (
        text: 'Proposed. The user sees your merge next to both versions in Noted and decides; nothing has changed yet.',
        isError: false,
      ),
      AiLinkError() => linkErrorOutput(response),
      _ => _error("Noted's answer wasn't understood."),
    };
  }

  /// What [code] grants, from the app: kind (box, page or binder), id, role (also
  /// `organize`)
  /// and expiry, as JSON.
  Future<ToolOutput> describeCode(String? code) async {
    final c = _clean(code);
    if (c == null || parseAiToken(c) == null) return _badCode;
    if (!await _running()) return linkErrorOutput(AiLinkClient.notRunning);
    final answer = _ifNoAnswer(await _client.send(AiLinkDescribeCode(code: c, session: session, app: app)));
    final response = await _told(c, answer, byApp: true);
    return switch (response) {
      AiLinkDescribed() => (
        text: const JsonEncoder.withIndent(
          '  ',
        ).convert({'kind': response.kind, 'id': response.id, 'role': response.role, 'expires': response.expires}),
        isError: false,
      ),
      AiLinkError() => linkErrorOutput(response),
      _ => _error("Noted's answer wasn't understood."),
    };
  }
}
