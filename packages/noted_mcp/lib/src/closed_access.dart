// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:noted_core/noted_core_read.dart';

import 'closed_write_result.dart';
import 'closed_writer.dart';
import 'library.dart';
import 'rollover_plan.dart';
import 'running_probe.dart';
import 'steward_watch.dart';
import 'tools.dart';

part 'closed_newer.dart';

/// What the AI is told for a code that the user has not approved yet.
const String approveInNotedFirst = 'Approve this code in Noted first. Open Noted: it will ask you.';

/// What the AI is told when Noted is closed and the box doesn't allow writes
/// while Noted is closed.
const String closedWritesOffText =
    "This box doesn't take writes while Noted is closed. Open Noted and try again, "
    'or ask the user to allow it in the box.';

/// What a steward is told when it sends `propose` while Noted is closed. The
/// server never writes the binder file, which holds the proposals.
const String stewardProposeClosedText = 'Open Noted to file a proposal, or add an inbox entry (add_inbox_entry).';

/// What a steward is told when its binder's steward box is of a version this
/// build doesn't read.
const String stewardNeedsUpdateText = 'This steward box was made by a newer version of Noted. Update Noted and its AI server.';

/// What a steward is told when its binder has two steward or inbox boxes.
const String stewardTwoBoxesText = 'This binder has two steward (or inbox) boxes. Delete one in Noted.';

/// What a steward is told when its steward box doesn't allow writes while
/// Noted is closed.
const String stewardClosedOffText =
    "This binder's steward doesn't write while Noted is closed. Open Noted and try again, "
    'or ask the user to allow it in the steward box.';

/// What a steward is told for a page it doesn't reach.
const String stewardNotReachableText = 'No such page, or this steward does not reach it.';

/// What a steward is told when the steward or inbox type isn't allowed where
/// its boxes are.
const String stewardTypeOffText = 'The steward is switched off on its page or binder.';

/// A binder listed in two folders whose steward settings are in the second.
const String stewardOtherFolderText = "This binder's steward settings are in another of its folders; open Noted to settle them.";

/// What a steward is told when its binder has no inbox box.
const String stewardNoInboxText = 'This binder has no steward inbox. Insert the steward again in Noted.';

/// What the AI is told when `ai-access.json` exists but can't be read.
const String storeUnreadableText = "Noted can't read its codes. Open Noted to fix it.";

/// What the AI is told when the running-lock file can't be opened or locked.
const String lockUnusableText =
    "Noted's running-lock file can't be opened or locked (an access or disk error), so nothing was written. "
    'Open Noted, or check its data folder, then try again.';

/// What the AI is told when the running-lock file isn't there.
const String openNotedOnceText = 'Open Noted once, then try again.';

/// The access log's `result` for a box code refused because its page has more
/// than one copy.
const String aiMcpResultAmbiguous = 'ambiguous';

/// The log result of a closed write refused because a binder file of the page's
/// folder or of a parent's folder is missing, unreadable or damaged.
const String aiMcpResultBinderUnusable = 'binder_unusable';

/// How long a closed write may hold the running lock, from the moment it is
/// taken until the page is first changed (run 2026-11-06-02).
const Duration defaultClosedHoldLimit = Duration(seconds: 5);

/// The data version of an AI box this build writes, and the only one it
/// writes into. Apart from the supported versions ([boxDataVersions]): what the
/// server can show never decides what it stamps. A test keeps it in that table.
const int aiWriteVersion = 1;

final Random _random = Random.secure();

/// Why [e] blocks, without the name of a copy that does: an AI isn't told what
/// else is in the binder's folder.
String _blockedText(StewardBlocked e) => e.copies.isEmpty ? e.reason : "A copy of the binder file can't be read.";

// A fresh revision id: 16 lowercase hex digits, as the app makes them.
String _newRev() {
  final b = StringBuffer();
  for (var i = 0; i < 8; i++) {
    b.write(_random.nextInt(256).toRadixString(16).padLeft(2, '0'));
  }
  return b.toString();
}

/// How the server answers a code-based request while Noted is not running
/// (invariant 4, wording of run 2026-11-01-03). It checks the code itself
/// against the saved code store, `ai-access.json` (read only; the hash of the
/// key, the expiry, the approval, the role and the target), works out what
/// the code reaches from the saved page files, and logs every request to the
/// server's own access log through [ClosedWriter]. A write is allowed only
/// for an AI box that has "allow writes while Noted is closed" on, within its
/// Writer permission, and goes straight into the page file.
///
/// While Noted runs none of this is used: the app decides over the link.
final class ClosedAccess {
  ClosedAccess(
    this.dataDir, {
    this.app,
    DateTime Function()? clock,
    this.beforeReplace,
    this.beforeRead,
    this.beforeHold,
    this.beforeRecheck,
    this.newPageIdForTest,
    this.holdLimit = defaultClosedHoldLimit,
    this.greets,
    this.decode = decodeBoxData,
    this.quiet = false,
    this.grantsStand,
  }) :
       _clock = clock ?? DateTime.now;

  final Directory dataDir;

  /// Called before each try takes the running lock, after every pre-check.
  /// Tests use it to change the world between the pre-checks and the hold.
  final Future<void> Function(int attempt)? beforeHold;

  /// Called at the start of the re-check under the hold (a test seam).
  final Future<void> Function(int attempt)? beforeRecheck;

  /// A test seam, null in production: the id of the next page `create_page`
  /// makes, so a test can put a file at that name beforehand.
  final String Function()? newPageIdForTest;

  /// The limit on a hold, from `take()` to the first change of the page.
  final Duration holdLimit;

  /// Whether Noted's link greets (asked under the hold). Null: never.
  final Future<bool> Function()? greets;

  /// Whether the grants of this computer a change rests on are still those it was
  /// allowed by, and the folder written to the one that was chosen, asked right
  /// before each publish; null when it rests on none.
  final bool Function(String folder)? grantsStand;

  /// Nothing is logged: to look at a code when no call uses it ([probe]).
  final bool quiet;

  /// The MCP client's name (and version), as sent to the app; recorded in the
  /// log, cleaned.
  final String? app;

  final DateTime Function() _clock;
  /// How box data is decoded (a test counts the calls).
  final BoxDecode decode;

  /// Called before each try to replace the page file, with the try's number
  /// (0 or 1). Tests use it to change the file at the worst moment.
  final Future<void> Function(int attempt)? beforeReplace;

  /// Called before each try reads the page file's bytes, after the library was
  /// loaded. Tests use it to change the page between the two.
  final Future<void> Function(int attempt)? beforeRead;

  /// A test seam, null in production: called at each step of a closed
  /// `rollover_box` (`copied`, `verified`, `beforeClear`, `live-writer` with the
  /// writer of a try of the live publish, so a test can set its seams), and once after another steward
  /// write's last check (`create-writer`, `replace-writer`) or in a write to a box (`write-writer`).
  Future<void> Function(String step, ClosedWriter writer)? rolloverSeam;

  /// A test seam, null in production: given to the writer of each `write_box`
  /// try as its [ClosedWriter.beforeAsideDelete] (after the publish, before the
  /// aside is dropped).
  Future<void> Function(File aside)? beforeAsideDelete;

  static AiLinkError _error(AiLinkCode c) => AiLinkError(c);

  Future<AiAccessView?> _store() async {
    final f = File('${dataDir.path}${Platform.pathSeparator}$aiAccessFileName');
    try {
      // No store: no code is known (the caller says to open Noted).
      if (!await f.exists()) return null;
      // Never the running-lock file itself (a synced link to it).
      final bytes = await (await LockIdentity.of(dataDir)).readBytes(f.path);
      if (bytes == null) return null;
      return AiAccessView.parse(utf8.decode(bytes));
    } on Object {
      // Damaged, or written by a newer app: no code is accepted.
      return null;
    }
  }

  static String _clean(String s, int max) {
    final t = s.replaceAll(RegExp(r'[\x00-\x1F\x7F-\x9F]'), ' ').trim();
    return t.length > max ? t.substring(0, max) : t;
  }

  // Logs the refusal [e] and gives it back. Noted asks the user because of a
  // `pending_approval` row, so "it will ask you" is said only once that row is
  // on the disk; otherwise the answer is `busy`.
  Future<AiLinkError> _refused(ClosedWriter writer, AiCode code, AiCodeTarget target, String op, AiLinkError e, [String? result]) async {
    final asks = e.message == approveInNotedFirst;
    final logged = await _log(writer, code, target, op, asks ? aiMcpResultPendingApproval : result ?? e.wireCode);
    return asks && !logged ? _error(AiLinkCode.busy) : e;
  }

  // False: the row is not on the disk.
  Future<bool> _log(ClosedWriter writer, AiCode code, AiCodeTarget target, String op, String result) async {
    if (quiet) return true;
    return writer.appendLog(
      AiMcpLogEntry(
        time: _clock().toUtc(),
        code: code.id,
        target: target,
        op: op,
        app: _clean(app ?? '', aiLinkMaxAppLength),
        label: _clean(code.label, 200),
        result: result,
      ).encode(),
    );
  }

  // Checks [token] up to approval. Returns the code and the store, or the
  // error to answer with (logged when the code is known). A code that lives in
  // an AI box's settings (0239) is found in the saved pages ([library], loaded
  // when not given) and composed with this machine's local row; [hit] is where
  // it was found.
  Future<_Checked> _check(String token, String op, {NotedLibrary? library}) async {
    _Checked no(AiLinkError e) => _Checked(error: e);
    final parsed = parseAiToken(token);
    if (parsed == null) return no(_error(AiLinkCode.badCode));
    final f = File('${dataDir.path}${Platform.pathSeparator}$aiAccessFileName');
    final view = await _store();
    if (view == null) {
      // A missing store means Noted never made a code here: ask to open it. A
      // damaged one accepts no code.
      return no(
        await f.exists()
            ? AiLinkError(AiLinkCode.busy, storeUnreadableText)
            : AiLinkError(AiLinkCode.notApproved, approveInNotedFirst),
      );
    }
    final legacy = view.verify(token, _clock());
    final writer = ClosedWriter(dataDir: dataDir, folders: const []);
    // An older build's code, unless its box has moved it into its settings or
    // the box's settings already hold it (a crash between the migration's
    // commit and the move mark): then the record governs it, the entry adding
    // only its local fields and what it was granted under ([_docDenied]).
    final unmoved = !(legacy.code != null && isMovedToDocument(legacy.code!)) && legacy.failure != AiCodeFailure.badCode;
    final legacyCode = legacy.code ?? view.code(parsed.id);
    if (unmoved && (legacyCode == null || legacyCode.target.kind != AiCodeTargetKind.box)) {
      return _legacyChecked(legacy, view, parsed.id, op, writer);
    }
    final lib = library ?? await NotedLibrary.load(dataDir);
    final hit = unmoved ? _docHitOfLegacy(lib, legacyCode!) : _docHit(lib, parsed.id);
    if (hit == null) return unmoved ? _legacyChecked(legacy, view, parsed.id, op, writer) : no(_error(AiLinkCode.badCode));
    // A code revoked here before it was migrated stays refused.
    if (view.code(parsed.id)?.isRevoked == true) return no(_error(AiLinkCode.badCode));
    final composed = hit.toAiCode(view.localRow(parsed.id));
    final verdict = verifyAiCode(token, [composed], _clock());
    if (!verdict.ok) {
      if (verdict.failure == AiCodeFailure.expired) {
        await _log(writer, composed, composed.target, op, AiLinkCode.expired.wire);
        return no(_error(AiLinkCode.expired));
      }
      return no(_error(AiLinkCode.badCode));
    }
    if (!composed.isApproved) {
      return no(await _refused(writer, composed, composed.target, op, AiLinkError(AiLinkCode.notApproved, approveInNotedFirst)));
    }
    return _Checked(code: composed, view: view, hit: hit);
  }

  // The older build's verdict, as before the codes moved into the document.
  Future<_Checked> _legacyChecked(AiCodeVerdict verdict, AiAccessView view, String id, String op, ClosedWriter writer) async {
    _Checked no(AiLinkError e) => _Checked(error: e);
    final code = verdict.code ?? view.code(id);
    if (!verdict.ok) {
      return switch (verdict.failure!) {
        AiCodeFailure.expired => () async {
          // The key matched, so the code is known; the holder is told.
          if (code != null) await _log(writer, code, code.target, op, AiLinkCode.expired.wire);
          return no(_error(AiLinkCode.expired));
        }(),
        AiCodeFailure.unreadable => no(AiLinkError(AiLinkCode.busy, storeUnreadableText)),
        AiCodeFailure.badCode => no(_error(AiLinkCode.badCode)),
      };
    }
    final c = verdict.code!;
    if (!c.isApproved) {
      return no(await _refused(writer, c, c.target, op, AiLinkError(AiLinkCode.notApproved, approveInNotedFirst)));
    }
    return _Checked(code: c, view: view);
  }

  // The settings of an AI box as stored, or null for a box the server doesn't
  // read settings from: another type or data version, or an encrypted box
  // (invariant 3). The gate comes before the decode ([_aiBoxJson]). Raw, so a
  // sealed box's tombstones still refuse (revokedOver); its codes grant
  // nothing because findDocCode reads them through grantingSettings.
  Object? _settingsOf(BoxRecord box) {
    final json = _aiBoxJson(box);
    return json == null ? null : settingsOfData(json);
  }

  // Where the box settings hold the older build's code [legacy]: looked for on
  // the page of the box it targets only, and only when that page allows the AI
  // box type, so a box the page disallows (or any other page's) is never
  // decoded for a code the box record doesn't hold. Null if there is none.
  DocCodeHit? _docHitOfLegacy(NotedLibrary library, AiCode legacy) {
    if (legacy.target.kind != AiCodeTargetKind.box) return null;
    final boxId = legacy.target.id;
    final found = _pageOfBox(library, boxId, legacy.target.page);
    final page = found.page;
    if (found.ambiguous || page == null) return null;
    if (!_typeAllowed(library, page, aiBoxTypeId)) return null;
    for (final h in findDocCode(page.page, legacy.id, _settingsOf)) {
      if (h.box.id == boxId && h.bound) return h;
    }
    return null;
  }

  // Where the code [id] grants: the AI box record, on a saved page, whose
  // settings list it and are its own box and page (B5). Null if there is none:
  // a code only in copies is inert. A tombstone over the box or any version in
  // its conflicts is kept on the hit ([DocCodeHit.isRevoked]).
  DocCodeHit? _docHit(NotedLibrary library, String id) {
    for (final p in library.pages) {
      if (quiet && !_typeAllowed(library, p, aiBoxTypeId)) continue;
      for (final h in findDocCode(p.page, id, _settingsOf)) {
        if (h.bound) return h;
      }
    }
    return null;
  }

  // An older build's code the box has tombstoned (set when a Writer code was
  // issued for the box, the code left live in the store): refused, listed in the
  // box's settings or not. Over the box and the versions in its conflicts.
  // [off]: the types the library disallows on the page.
  _Deny? _legacyDenied(NotedPage page, String codeId, String boxId, List<PageMeta> parents, Binder? binder, Set<String> off) {
    final box = page.node(boxId);
    if (box is! BoxRecord || box.typeId != aiBoxTypeId) return null;
    // The type gate comes before any decode: a box the page or binder disallows is never read.
    if (off.contains(aiBoxTypeId) || !effectiveBoxTypeAllowed(aiBoxTypeId, [page.meta, ...parents], binder: binder).allowed) {
      return const _Deny(AiLinkCode.notWritable);
    }
    return boxRefusesCode(box, codeId, _settingsOf) ? const _Deny(AiLinkCode.badCode) : null;
  }

  // Why the code [codeId] may not write box [boxId] of [page] (the page as the
  // write is about to publish it), from the settings in the box's record and
  // this machine's row in [view]: null if allowed. The record decides the code,
  // its tombstones (over conflict versions too), closed writes and the Writer
  // permission; the row decides whether a loosening synced since the approval
  // must be asked about first (B8).
  _Deny? _docDenied(NotedPage page, String codeId, String boxId, AiLinkMode mode, AiAccessView view) {
    DocCodeHit? hit;
    for (final h in findDocCode(page, codeId, _settingsOf)) {
      if (h.box.id == boxId && h.bound) hit = h;
    }
    if (hit == null || hit.isRefused) return const _Deny(AiLinkCode.badCode);
    final row = view.localRow(codeId);
    if (row == null || !row.isApproved) {
      return const _Deny(AiLinkCode.notApproved, approveInNotedFirst, aiMcpResultPendingApproval);
    }
    if (!hit.access.closedWrites) return const _Deny(AiLinkCode.notWritable, closedWritesOffText);
    if (!hit.access.writerPermission.allows(mode)) return const _Deny(AiLinkCode.notPermitted);
    // An entry not yet marked moved was granted under this file's settings for
    // the box.
    final granted = row.grantedUnder ?? (view.code(codeId) != null ? view.legacyGrantedUnder(boxId) : AiGrantedUnder.narrowest);
    if (granted.loosenedBy(AiGrantedUnder.of(hit.access))) {
      return const _Deny(AiLinkCode.notApproved, approveInNotedFirst, aiMcpResultPendingApproval);
    }
    return null;
  }

  // Why an older build's box code [code] may not read its box, from the pages
  // as the files hold them: the box's settings list its id under `revoked`
  // (with a code entry or without one, over the versions in its conflicts too).
  // The type gate comes before any decode. The page the code's target names is
  // the one checked (a page that is listed but can't be read is busy, one that
  // is not listed refuses); a target naming no page is checked on every page
  // read that holds the box, and an unrelated page that can't be read never
  // refuses. Null: no objection, given only after the box's settings were read.
  AiLinkCode? _legacyReadDenied(NotedLibrary library, AiCode code) {
    final boxId = code.target.id;
    final named = code.target.page;
    AiLinkCode? onPage(LibraryPage p) {
      final box = p.page.node(boxId);
      if (box is! BoxRecord) return named == null ? null : AiLinkCode.noBox;
      if (box.typeId != aiBoxTypeId) return null; // no AI settings to tombstone anything
      if (!_typeAllowed(library, p, box.typeId)) return AiLinkCode.notWritable;
      final json = _aiBoxJson(box);
      if (json == null) return AiLinkCode.notWritable;
      final settings = settingsOfData(json);
      if (settings != null && !isKnownBoxSettings(settings)) return AiLinkCode.notWritable;
      if (boxRefusesCode(box, code.id, _settingsOf)) return AiLinkCode.badCode;
      return null;
    }

    if (named != null) {
      final p = library.page(named);
      if (p == null) {
        // Not read: listed (a file that may be that page) is busy, else the
        // page is not there.
        final listings = library.sources?.listings.values ?? const <FolderListing>[];
        for (final l in listings) {
          for (final e in l.carried.entries) {
            if (library.pages.any((q) => q.path == e.key)) continue;
            if (e.value.unknown || e.value.ids.contains(named)) return AiLinkCode.busy;
          }
        }
        return AiLinkCode.noBox;
      }
      // The box on that page; if it is not there it may have moved, and the
      // pages holding it count.
      if (p.page.node(boxId) is BoxRecord) return onPage(p);
    }
    for (final p in library.pages) {
      if (p.page.node(boxId) is! BoxRecord) continue;
      final d = onPage(p);
      if (d != null) return d;
    }
    return null;
  }

  // ---------------------------------------------------------------------------
  // reads

  /// What [token] reads for [action], from the saved files: an
  /// [AiLinkBoxGrant] (a box code, for `read_box` only) or an
  /// [AiLinkPagesGrant], or an [AiLinkError].
  Future<AiLinkResponse> grant(String token, AiLinkAction action, {String? target}) async {
    final op = action.wire;
    final r = await _check(token, op);
    // An Organize code reads as a binder Reader (0239): the binder's pages its
    // steward reaches.
    if (r.error != null && r.error!.code == AiLinkCode.badCode) {
      final library = await NotedLibrary.load(dataDir);
      final steward = await _stewardCheck(token, op, library);
      if (steward is _StewardChecked) {
        await _log(ClosedWriter(dataDir: dataDir, folders: const []), steward.ai, AiCodeTarget.binder(steward.binder), op, aiMcpResultOk);
        return AiLinkGranted(
          AiLinkPagesGrant(pages: [
            for (final p in library.pages)
              if (_reaches(library, p, steward.binder)) p.id,
          ]),
        );
      }
      if (steward is AiLinkError && steward.code != AiLinkCode.badCode) return steward;
    }
    if (r.error != null) return r.error!;
    final code = r.code!;
    // A box code asked for another box: no such box, and not worth a log line.
    if (code.target.kind == AiCodeTargetKind.box &&
        action == AiLinkAction.readBox &&
        target != null &&
        target != code.target.id) {
      return _error(AiLinkCode.noBox);
    }
    final writer = ClosedWriter(dataDir: dataDir, folders: const []);
    Future<AiLinkResponse> done(AiLinkCode c, [AiCodeTarget? target, String? message, String? result]) async {
      await _log(writer, code, target ?? code.target, op, result ?? c.wire);
      return message == null ? _error(c) : AiLinkError(c, message);
    }

    if (!code.canRead) return done(AiLinkCode.wrongRole);
    final legacyBox = code.target.kind == AiCodeTargetKind.box && !isDocumentCode(code);
    final library = await NotedLibrary.load(dataDir, keepSources: legacyBox);
    if (legacyBox && action == AiLinkAction.readBox) {
      // An older build's box code obeys the tombstones in the box's settings (listed there or not).
      final denied = _legacyReadDenied(library, code);
      if (denied != null) return done(denied);
    }
    switch (code.target.kind) {
      case AiCodeTargetKind.box:
        if (action != AiLinkAction.readBox) return done(AiLinkCode.wrongRole);
        final found = _pageOfBox(library, code.target.id, code.target.page);
        // A page with more than one copy: the server can't tell which one the
        // app chose, so it reads none (the hint is checked before any lookup).
        if (found.ambiguous) {
          return done(AiLinkCode.notWritable, null, ambiguousPageText, aiMcpResultAmbiguous);
        }
        final page = found.page;
        if (page == null) return done(AiLinkCode.noBox);
        // A code in the document grants only on its own page (B5).
        if (isDocumentCode(code) && page.id != code.target.page) return done(AiLinkCode.noBox);
        final target = AiCodeTarget.box(code.target.id, page: page.id);
        await _log(writer, code, target, op, aiMcpResultOk);
        return AiLinkGranted(AiLinkBoxGrant(box: code.target.id, page: page.id));
      case AiCodeTargetKind.page:
      case AiCodeTargetKind.binder:
        await _log(writer, code, code.target, op, aiMcpResultOk);
        return AiLinkGranted(AiLinkPagesGrant(pages: _covered(library, code.target)));
      case null:
        return done(AiLinkCode.wrongRole);
    }
  }

  // The page holding box [boxId]: [hint] if it has it, else the first page
  // (by id) that does. [ambiguous]: the hint, or the page found, has more than
  // one copy (the hint is checked first, so a hint page with copies never
  // falls back to another page that holds the same box id).
  ({LibraryPage? page, bool ambiguous}) _pageOfBox(NotedLibrary library, String boxId, String? hint) {
    bool has(LibraryPage p) => p.page.node(boxId) is BoxRecord;
    if (hint != null && library.isAmbiguous(hint)) return (page: null, ambiguous: true);
    final h = hint == null ? null : library.page(hint);
    if (h != null && has(h)) return (page: h, ambiguous: false);
    // By id, then the standalone entry before a binder's, then by folder, so
    // the result never depends on the order the library listed its pages in.
    final all = [...library.pages]
      ..sort((a, b) {
        final byId = a.id.compareTo(b.id);
        if (byId != 0) return byId;
        final byTree = (a.location.binder == null ? 0 : 1).compareTo(b.location.binder == null ? 0 : 1);
        if (byTree != 0) return byTree;
        return a.location.path.compareTo(b.location.path);
      });
    for (final p in all) {
      if (has(p)) return (page: p, ambiguous: library.isAmbiguous(p.id));
    }
    return (page: null, ambiguous: false);
  }

  // Whether two pages are in the same page tree: the app and the library keep
  // one tree for all standalone folders together, and one per binder.
  static bool _sameTree(LibraryPage a, LibraryPage b) => _treeKey(a) == _treeKey(b);

  static String? _treeKey(LibraryPage p) => p.location.binder == null ? null : p.location.path;

  // The pages a page or binder code reads: the page and its subpages (in its
  // own tree), or the binder's pages; minus Guarded pages (own,
  // inherited or tightened) and pages in locked binders.
  List<String> _covered(NotedLibrary library, AiCodeTarget target) {
    final Iterable<LibraryPage> pages;
    if (target.kind == AiCodeTargetKind.binder) {
      pages = [
        for (final p in library.pages)
          if (p.location.binder?.id == target.id) p,
      ];
    } else {
      final root = library.page(target.id);
      if (root == null) return const [];
      final same = {
        for (final p in library.pages)
          if (_sameTree(p, root)) p.id: p,
      };
      bool under(LibraryPage p) {
        final seen = <String>{p.id};
        var at = p.page.meta.parentId;
        while (at != null && seen.add(at)) {
          if (at == root.id) return true;
          at = same[at]?.page.meta.parentId;
        }
        return false;
      }

      pages = [
        for (final p in same.values)
          if (p.id == root.id || under(p)) p,
      ];
    }
    return [
      for (final p in pages)
        if (!p.locked && p.access != AiAccess.guarded) p.id,
    ];
  }

  // ---------------------------------------------------------------------------
  // looking at a code without a call (the local grants)

  /// Why a call with the code [token] would read no page now, by the saved files;
  /// null when it would, until the code expires.
  Future<({AiLinkCode? refusal, DateTime? expires})> readCheck(String token) async {
    final r = await _check(token, '');
    return (refusal: r.error?.code ?? (r.code!.canRead ? null : AiLinkCode.wrongRole), expires: r.code?.expires);
  }

  /// The folders of [library] where the code [id] belongs, by path: those of its
  /// page, its box or its binder. Its key isn't checked. Empty when the saved
  /// files don't say. A box its page disallows isn't read (0266): it counts where
  /// this computer last found the code.
  Future<Set<String>> homesOf(String id, NotedLibrary library) async {
    final out = <String>{};
    final store = await _store();
    final target = store?.code(id)?.target;
    final row = store?.localRow(id);
    bool holds(LibraryPage? p) => p?.page.node(target!.id) is BoxRecord;
    // A box id is only unique on its page: the page the code names comes first.
    final named = target?.page == null ? null : library.page(target!.page!);
    for (final p in library.pages) {
      final at = switch (target?.kind) {
        AiCodeTargetKind.page => p.id == target!.id,
        AiCodeTargetKind.box => holds(p) && (p.id == named?.id || !holds(named)),
        _ => false,
      };
      final inBox = _typeAllowed(library, p, aiBoxTypeId)
          ? findDocCode(p.page, id, _settingsOf).any((h) => h.bound)
          : row != null && p.id == row.page && row.box != null && p.page.node(row.box!) is BoxRecord;
      if (at || inBox) out.add(p.location.path);
    }
    for (final l in library.binders) {
      final whole = target?.kind == AiCodeTargetKind.binder && target!.id == l.binder!.id;
      if (whole || l.binder!.steward?.data.code(id) != null) out.add(l.path);
    }
    for (final b in _stewardBoxes(library)) {
      if (b.data?.code(id) != null) out.add(b.page.location.path);
    }
    return out;
  }

  /// Whether the saved codes are there and can't be read.
  Future<bool> get storeUnreadable async =>
      await _store() == null && await File('${dataDir.path}${Platform.pathSeparator}$aiAccessFileName').exists();

  /// Whether [token] has the key of a code that is there and hasn't expired,
  /// approved or not.
  Future<bool> holdsKey(String token, String op, NotedLibrary library) async {
    bool known(AiLinkCode? c) => !const {AiLinkCode.badCode, AiLinkCode.busy, AiLinkCode.expired}.contains(c);
    if (known((await _check(token, op, library: library)).error?.code)) return true;
    final steward = await _stewardCheck(token, op, library);
    return steward is! AiLinkError || known(steward.code);
  }

  /// What the code [token] is good for in a call of [op], checked against
  /// [library] and the store as a call with it is. Null: refused.
  Future<ProbedCode?> probe(String token, String op, NotedLibrary library) async {
    final r = await _check(token, op, library: library);
    if (r.error != null) {
      if (r.error!.code != AiLinkCode.badCode) return null;
      final steward = await _stewardCheck(token, op, library);
      return steward is _StewardChecked ? ProbedCode._(binderId: steward.binder, organizes: true) : null;
    }
    final code = r.code!;
    final target = code.target;
    switch (target.kind) {
      case AiCodeTargetKind.binder:
        return ProbedCode._(binderId: target.id, readsPages: code.canRead);
      case AiCodeTargetKind.page:
        final page = library.page(target.id);
        return page == null ? null : ProbedCode._(page: page, readsPages: code.canRead);
      case AiCodeTargetKind.box:
        final found = _pageOfBox(library, target.id, target.page);
        final page = found.page;
        if (page == null || found.ambiguous) return null;
        if (isDocumentCode(code) && page.id != target.page) return null;
        if (!_typeAllowed(library, page, aiBoxTypeId)) return null;
        final box = page.page.node(target.id);
        if (box is BoxRecord && (stewardBoxIsEncrypted(box) || boxRefusesCode(box, code.id, _settingsOf))) return null;
        return ProbedCode._(
          page: page,
          writesBox: code.canWriteBox ? target.id : null,
          permission: r.hit?.access.writerPermission ?? r.view!.writerPermission(target.id),
        );
      case null:
        return null;
    }
  }

  // ---------------------------------------------------------------------------
  // writes

  /// Writes [content] (markdown) to the AI box [boxId] with the Writer code
  /// [token], straight into its page file, while holding the shared running
  /// lock (run 2026-11-06-02). Every refusal is an [AiLinkError] and nothing
  /// is changed. [ClosedWriteResult.runningNow] says Noted turned out to be
  /// running: the caller sends the write over the link instead.
  ///
  /// [expectRevision] (task 7, 0264): a write, an append too, is refused as
  /// `stale` unless the box in the exact bytes it would replace has that
  /// content revision ([boxContentRevision]). An entry that landed answers
  /// "written" before `stale` does.
  ///
  /// [entryId] (run 2026-12-13-02): an append that landed under this id before,
  /// here or in the app, is answered as written and not written again. Each try
  /// leaves its rows ([AiEntryRow]) on the access log.
  Future<ClosedWriteResult> write({
    required String token,
    required String boxId,
    required AiLinkMode mode,
    required String content,
    String? expectRevision,
    String? entryId,
  }) {
    // Closed writes in this process run one after another, so two never race
    // on the same page file.
    final run = _queue.then((_) async {
      // A second try if the file changed between reading and writing it.
      // Every check runs again on the page as it is now, and each try takes
      // its own hold.
      for (var attempt = 0; attempt < 2; attempt++) {
        final r = await _writeOnce(attempt, token, boxId, mode, content, expectRevision, entryId);
        if (r != null) return r;
      }
      throw StateError('unreachable');
    });
    _queue = run.then((_) {}, onError: (_) {});
    return run;
  }

  static Future<void> _queue = Future.value();

  // One try: every pre-check, then the hold and the re-check, then the write.
  // Null: the file changed under it and the caller should look again (on the
  // last try the answer is `busy`).
  Future<ClosedWriteResult?> _writeOnce(
    int attempt,
    String token,
    String boxId,
    AiLinkMode mode,
    String content,
    String? expectRevision,
    String? entryId,
  ) async {
    const op = 'write_box';
    final r = await _check(token, op);
    if (r.error != null) return ClosedWriteResult.response(r.error!);
    final code = r.code!;
    final view = r.view!;
    final writer0 = ClosedWriter(dataDir: dataDir, folders: const []);
    Future<ClosedWriteResult> done(AiLinkCode c, [LibraryPage? page, String? message, String? result]) async {
      final target = AiCodeTarget.box(boxId, page: page?.id ?? code.target.page);
      return ClosedWriteResult.response(await _refused(writer0, code, target, op, message == null ? _error(c) : AiLinkError(c, message), result));
    }

    final denied = _denied(code, view, boxId, mode, null);
    if (denied != null) return done(denied.code, null, denied.message);
    final library = await NotedLibrary.load(dataDir, keepSources: true);
    final doc = isDocumentCode(code);
    Future<ClosedWriteResult> ambiguous([LibraryPage? page]) =>
        done(AiLinkCode.notWritable, page, ambiguousPageText, aiMcpResultAmbiguous);
    final found = _pageOfBox(library, boxId, code.target.page);
    if (found.ambiguous) return ambiguous(found.page);
    final page = found.page;
    if (page == null || page.path == null) return done(AiLinkCode.noBox);
    // [_pageOfBox] gives the standalone entry when the file has both (the
    // library lists those first, and the fallback orders them first): its tree
    // reaches every folder the parents may be in.
    final deniedOnPage = doc ? _docDenied(page.page, code.id, boxId, mode, view) : _denied(code, view, boxId, mode, page);
    if (deniedOnPage != null) return done(deniedOnPage.code, page, deniedOnPage.message, deniedOnPage.result);
    final chain = _chain(library, page);
    // A folder listed as standalone and as a binder has an entry in each tree
    // for the same file: the box type must be allowed in both.
    final others = [
      for (final p in library.pages)
        if (p.path == page.path && !identical(p, page)) (_chain(library, p), p.location.binder),
      // The same for every page above it: a parent in a folder listed both ways
      // also has its binder entry, whose binder rules reach this page too. The
      // view's metas start with the page's own, as the other views' do.
      for (final a in chain.pages.skip(1))
        for (final p in library.pages)
          if (a.path != null && p.path == a.path && !identical(p, a) && p.location.binder != null)
            (_viewBelow(page, _chain(library, p)), p.location.binder),
    ];
    // Before any hold: the page, a page above it or the page its chain ended
    // at has more than one copy, so its access, settings and bytes can't be
    // taken from the copy the server picked.
    bool chainAmbiguous(_Chain c) =>
        c.pages.any((p) => library.isAmbiguous(p.id)) || (c.endId != null && library.isAmbiguous(c.endId!));
    if (chainAmbiguous(chain) || others.any((o) => chainAmbiguous(o.$1))) return ambiguous(page);
    final box = page.page.node(boxId);
    if (box is! BoxRecord || box.typeId != aiBoxTypeId || isEncrypted(box)) return done(AiLinkCode.notWritable, page);
    // A box saved by another data version is refused before the hold; _spliced
    // checks again on the exact bytes.
    if (box.dataVersion != aiWriteVersion) return done(AiLinkCode.notWritable, page);
    // A sealed box is refused before the hold; _spliced checks again on the
    // exact bytes.
    if (sealRefusal(box) case final why?) return done(AiLinkCode.notWritable, page, why);
    if (!effectiveBoxTypeAllowed(box.typeId, chain.metas, binder: page.location.binder).allowed ||
        others.any((o) => !effectiveBoxTypeAllowed(box.typeId, o.$1.metas, binder: o.$2).allowed)) {
      return done(AiLinkCode.notWritable, page);
    }
    // A binder file that is missing, can't be read or doesn't parse leaves its
    // binder out of the library, and with it the box-type rules of that binder:
    // for the page and every page above it, a folder listed as a binder whose
    // file can't be used refuses.
    final usable = library.sources?.binderUsable;
    if (usable != null && chain.pages.any((p) => usable[NotedLibrary.binderFilePath(p.location.path)] == false)) {
      return done(AiLinkCode.notWritable, page, binderUnusableText, aiMcpResultBinderUnusable);
    }
    // The library's own strict reading; after the binder file, whose refusal
    // says more.
    if (page.disallowed.contains(box.typeId)) return done(AiLinkCode.notWritable, page);
    if (blocksAiWrite(box)) {
      // A recorded version that can't be read may hold a tombstone of an older
      // build's code: the code's own refusal comes first.
      final refused = doc || box.isConflicted
          ? null
          : _legacyDenied(page.page, code.id, boxId, chain.metas.skip(1).toList(), page.location.binder, page.disallowed);
      return refused != null ? done(refused.code, page) : done(AiLinkCode.conflict, page, aiConflictText(box));
    }
    if (page.locked) return done(AiLinkCode.locked, page);
    _pruneSources(library, page, chain);

    final writer = ClosedWriter(dataDir: dataDir, folders: library.folders)..beforeAsideDelete = beforeAsideDelete;
    await rolloverSeam?.call('write-writer', writer);
    // A row about this entry, as extra keys on a line of the access log.
    Future<bool> logEntry(AiEntryRow row) => writer.appendLog(
      jsonEncode({
        ...AiMcpLogEntry(
          time: row.time,
          code: code.id,
          target: AiCodeTarget.box(boxId, page: page.id),
          op: aiEntryLogOp,
          app: _clean(app ?? '', aiLinkMaxAppLength),
          label: _clean(code.label, 200),
          result: aiMcpResultOk,
        ).toJson(),
        ...row.toJson(),
      }),
    );
    final aiMode = switch (mode) {
      AiLinkMode.append => AiWriteMode.append,
      AiLinkMode.replaceAi => AiWriteMode.replaceAiText,
      AiLinkMode.replace => AiWriteMode.replace,
    };

    // ---- The hold -------------------------------------------------------
    if (beforeHold != null) await beforeHold!(attempt);
    final hold = await LockGate.instance.take(dataDir);
    switch (hold.lockClass) {
      case LockClass.running:
      case LockClass.unusable:
        return ClosedWriteResult.running(hold.lockClass);
      case LockClass.noLockFile:
        return done(AiLinkCode.busy, page, openNotedOnceText);
      case LockClass.held:
        break;
    }
    // The limit is a timer, not only a check: at the limit the hold is let go
    // even while a read or a temp write is still blocked, unless the page has
    // been changed (committed).
    var expired = false;
    // Whether the commit was given and not taken back: the page may have been
    // replaced, so a try of an entry that fails with `busy` or `refused` now
    // stays `started` (0264). Set when [mayCommit] says yes; cleared only by
    // [uncommit], which the writer calls only when the page is known to be as it
    // was: the move aside failed, or the publish was refused by the system and
    // the page put back.
    var committed = false;
    var timerDue = false; // the limit passed while committed
    final timer = Timer(holdLimit, () {
      if (committed) {
        timerDue = true;
        return;
      }
      expired = true;
      unawaited(hold.release());
    });
    // The code's expiry, known after the last re-check: it can pass while the
    // temporary file is written, so the commit asks the clock (no I/O).
    DateTime? codeExpires;
    var passedExpiry = false;
    var grantsGone = false;
    bool granted(String folder) => !(grantsGone = grantsStand?.call(folder) == false);
    writer.isGranted = granted;
    // The move aside failed on a sharing violation and will be tried again: the
    // page has not changed, so the limit applies again, and has passed if it ran
    // out meanwhile (0144).
    void uncommit() {
      committed = false;
      if (timerDue && !expired) {
        expired = true;
        unawaited(hold.release());
      }
    }

    bool mayCommit() {
      if (expired) return false;
      final until = codeExpires;
      if (until != null && !_clock().isBefore(until)) {
        passedExpiry = true;
        return false;
      }
      if (!granted(File(page.path!).parent.path)) return false;
      committed = true;
      return true;
    }

    // What happens under the hold: a result to give (already logged), a
    // refusal to log, a written marker, or null (look again).
    Future<Object?> held() async {
      final greeter = greets;
      if (greeter != null && await greeter()) return ClosedWriteResult.running(LockClass.running);
      if (expired) return _Refusal(AiLinkCode.busy, page);
      // ---- The re-check ---------------------------------------------------
      if (beforeRecheck != null) await beforeRecheck!(attempt);
      if (expired) return _Refusal(AiLinkCode.busy, page);
      final again = await _check(token, op, library: library);
      if (again.error != null) return ClosedWriteResult.response(again.error!);
      if (expired) return _Refusal(AiLinkCode.busy, page);
      // A code in the document is checked on the page's exact bytes below.
      final nowDenied = doc ? null : _denied(again.code!, again.view!, boxId, mode, page);
      if (nowDenied != null) return _Refusal(nowDenied.code, page, nowDenied.message);
      final same = await _eligibilityUnchanged(library, page, chain, () => expired);
      if (same == null) return _Refusal(AiLinkCode.busy, page);
      if (!same) return attempt == 0 ? null : _Refusal(AiLinkCode.busy, page);
      // ---- The read and the write -----------------------------------------
      final List<int> bytes;
      try {
        if (beforeRead != null) await beforeRead!(attempt);
        final read = await NotedLibrary.readSource(await LockIdentity.of(dataDir), page.path!);
        if (read == null) return _Refusal(AiLinkCode.noBox, page);
        bytes = read;
      } on Object {
        return _Refusal(AiLinkCode.noBox, page);
      }
      if (expired) return _Refusal(AiLinkCode.busy, page);
      // The page's own settings are checked again on these exact bytes, which
      // are also what the replacement guard expects; its parents are from the
      // library load (and shown unchanged just now).
      final next = _spliced(
        bytes,
        boxId,
        code.id,
        aiMode,
        content,
        page.id,
        page.page.meta.parentId,
        chain.metas.skip(1).toList(),
        page.location.binder,
        page.disallowed,
        [for (final o in others) (o.$1.metas.skip(1).toList(), o.$2)],
        doc ? (NotedPage p) => _docDenied(p, code.id, boxId, mode, again.view!) : (NotedPage p) => _legacyDenied(p, code.id, boxId, chain.metas.skip(1).toList(), page.location.binder, page.disallowed),
        expectRevision,
      );
      // The page moved under another parent since the library load: look again.
      if (next == null) return attempt == 0 ? null : _Refusal(AiLinkCode.busy, page);
      if (next is AiLinkCode) return _Refusal(next, page);
      // `stale` waits for the entry check: an entry that landed answers
      // "Already written" whatever the box holds now (0264, rule 3).
      if (next is _Deny && next.code != AiLinkCode.stale) return _Refusal(next.code, page, next.message, next.result);
      final stale = next is _Deny ? next : null;
      if (expired) return _Refusal(AiLinkCode.busy, page);
      // ---- The entry (`entry_id`) -----------------------------------------
      // The logs are read after the bytes: a writer that landed in between has
      // changed the bytes, so the replacement below fails and the next try
      // reads its rows.
      AiEntryRow? row;
      // A refusal before the replacement: nothing was published.
      Future<Object?> stop(Object? answer) async {
        if (row case final r?) await logEntry(r.to(AiEntryState.voided, _clock().toUtc()));
        return answer;
      }

      if (entryId != null) {
        final byApp = await _entryRows(aiEntriesFileName);
        final byServer = await _entryRows(aiMcpLogFileName);
        if (byApp == null || byServer == null) return _Refusal(AiLinkCode.busy, page, aiEntryLogText);
        if (expired) return _Refusal(AiLinkCode.busy, page);
        final onFile = _revisionIn(bytes, boxId);
        final hash = aiEntryContentHash(content);
        final view = aiEntryStanding(
          [...byApp, ...byServer],
          code: code.id,
          box: boxId,
          entry: entryId,
          content: hash,
          now: _clock().toUtc(),
        );
        switch (view.standing) {
          case AiEntryStanding.otherContent:
            return _Refusal(AiLinkCode.badRequest, page, aiEntryOtherContentText);
          case AiEntryStanding.landed:
            return _Written(false, view.row!.after, true);
          // Only the app can look in its recovery (0235).
          case AiEntryStanding.kept:
            return _Refusal(AiLinkCode.busy, page, aiEntryOpenNotedText);
          case AiEntryStanding.unfinished:
            if (view.unfinished.any(byApp.contains)) return _Refusal(AiLinkCode.busy, page, aiEntryOpenNotedText);
            final settled = settleAiEntry(view.unfinished, onFile, page: page.id, held: false);
            switch (settled.outcome) {
              case AiEntryOutcome.landed:
                await logEntry(settled.row!.to(AiEntryState.landed, _clock().toUtc(), after: onFile));
                return _Written(false, onFile, true);
              case AiEntryOutcome.unknown:
                return _Refusal(AiLinkCode.saveFailed, page, aiEntryUnsureText);
              case AiEntryOutcome.notLanded:
                break;
            }
          case AiEntryStanding.none:
            break;
        }
        if (stale != null) return _Refusal(stale.code, page, stale.message, stale.result);
        final started = AiEntryRow(
          time: _clock().toUtc(),
          code: code.id,
          box: boxId,
          page: page.id,
          entry: entryId,
          content: hash, attempt: _newRev(),
          state: AiEntryState.started,
          before: onFile,
          after: _revisionIn(next as List<int>, boxId),
        );
        // Without its row a write could land twice: nothing is written.
        if (!await logEntry(started)) return _Refusal(AiLinkCode.busy, page, aiEntryLogText);
        row = started;
        if (expired) return stop(_Refusal(AiLinkCode.busy, page));
      }
      if (stale != null) return _Refusal(stale.code, page, stale.message, stale.result);
      // The saved codes are read once more after the page read and the
      // splice, the last wait before the replace: a store that changed under
      // the hold (a synced copy) is honoured. Noted itself can't change it
      // while the hold is kept.
      final last = await _check(token, op, library: library);
      if (last.error != null) return stop(ClosedWriteResult.response(last.error!));
      // A code in the document: its record as these bytes hold it, with the
      // local row read again just now.
      final lastPage = _pageOf(bytes);
      if (lastPage == null) return stop(_Refusal(AiLinkCode.saveFailed, page));
      final lastDenied = doc
          ? _docDenied(lastPage, code.id, boxId, mode, last.view!)
          : (_denied(last.code!, last.view!, boxId, mode, page) ?? _legacyDenied(lastPage, code.id, boxId, chain.metas.skip(1).toList(), page.location.binder, page.disallowed));
      if (lastDenied != null) return stop(_Refusal(lastDenied.code, page, lastDenied.message, lastDenied.result));
      codeExpires = last.code!.expires;
      if (expired) return stop(_Refusal(AiLinkCode.busy, page));
      if (beforeReplace != null) await beforeReplace!(attempt);
      switch (await writer.replacePage(
        page.path!,
        expected: bytes,
        text: next as List<int>,
        alive: () => !expired,
        mayCommit: mayCommit,
        abandonCommit: uncommit,
      )) {
        case PageReplace.done:
          final wrote = _pageOf(next)?.node(boxId);
          final revision = _revisionIn(next, boxId);
          if (row case final r?) await logEntry(r.to(AiEntryState.landed, _clock().toUtc(), after: revision));
          return _Written(wrote is BoxRecord && rolloverDue(wrote), revision);
        // `changed`: the page differed from what was read, and any changed
        // file was put back, so nothing was published: the try is void, also
        // after the commit. Before the commit (or after it was taken back) the
        // page was not touched either. For `busy` and `refused` past the commit
        // the page may or may not hold the write: the answer says so, and a try
        // of an entry stays `started`, and the box settles it later.
        case PageReplace.changed:
          return stop(attempt == 0 ? null : _Refusal(AiLinkCode.busy, page));
        case PageReplace.busy:
          if (committed) return _Refusal(AiLinkCode.busy, page, aiPublicationUnsureText);
          // Asked before anything moved: nothing was published.
          if (grantsGone) return stop(_Refusal(AiLinkCode.busy, page, localGrantsChangedText));
          return stop(_Refusal(passedExpiry ? AiLinkCode.expired : AiLinkCode.busy, page));
        // Published but not confirmed (discovery R-7): it may have landed. No
        // landed row, no retry; a `started` row stays for the box to settle.
        case PageReplace.unconfirmed:
          return _Refusal(AiLinkCode.busy, page, aiPublicationUnsureText);
        case PageReplace.refused:
          if (committed) return _Refusal(AiLinkCode.busy, page, aiPublicationUnsureText);
          return stop(_Refusal(AiLinkCode.saveFailed, page));
      }
    }

    final Object? outcome;
    try {
      outcome = await held();
    } finally {
      timer.cancel();
      // Right after the write, before the log (which is allowed at any time).
      await hold.release();
    }
    switch (outcome) {
      case null:
        return null;
      case ClosedWriteResult():
        return outcome;
      case _Refusal():
        return done(outcome.code, outcome.page, outcome.message, outcome.result);
      case _Written():
        await _log(writer, code, AiCodeTarget.box(boxId, page: page.id), op, aiMcpResultOk);
        return ClosedWriteResult.response(
          AiLinkWritten(box: boxId, rolloverDue: outcome.due, revision: outcome.revision, duplicate: outcome.duplicate),
        );
      default:
        throw StateError('unreachable');
    }
  }

  // The content revision of AI box [boxId] in the page file bytes [bytes].
  String? _revisionIn(List<int> bytes, String boxId) {
    final box = _pageOf(bytes)?.node(boxId);
    final json = box is BoxRecord ? _aiBoxJson(box) : null;
    return json == null ? null : boxContentRevision(json);
  }

  // The `entry_id` rows of the log [name] in the data folder: none when the file
  // isn't there. One that is there but can't be read (the app may hold it
  // locked) is tried again for up to a second; then null, never taken as empty.
  Future<List<AiEntryRow>?> _entryRows(String name) async {
    final path = '${dataDir.path}${Platform.pathSeparator}$name';
    final waited = Stopwatch()..start();
    while (true) {
      try {
        // Never the running-lock file itself (a synced link to it).
        final bytes = await ClosedWriter.readingLog(dataDir, () async => (await LockIdentity.of(dataDir)).readBytes(path));
        if (bytes != null) return parseAiEntryRows(utf8.decode(bytes, allowMalformed: true));
        if (await FileSystemEntity.type(path) == FileSystemEntityType.notFound) return const [];
      } on Object {
        // Tried again below.
      }
      if (waited.elapsed >= const Duration(seconds: 1)) return null;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }

  // Why the code may not write [boxId] now, from the saved store: the role, the
  // target, and (with [page] known) the box's closed-writes switch and Writer
  // permission. Null: allowed so far.
  _Deny? _denied(
    AiCode code,
    AiAccessView view,
    String boxId,
    AiLinkMode mode,
    LibraryPage? page,
  ) {
    if (!code.canWriteBox) return const _Deny(AiLinkCode.wrongRole);
    if (boxId != code.target.id) return const _Deny(AiLinkCode.noBox);
    if (page == null) return null;
    // Only a box that allows it: off by default, and never with ask-first.
    if (!view.closedWrites(boxId)) return const _Deny(AiLinkCode.notWritable, closedWritesOffText);
    if (!view.writerPermission(boxId).allows(mode)) return const _Deny(AiLinkCode.notPermitted);
    return null;
  }

  // The page in [bytes] (a byte order mark allowed), or null if it can't be
  // read.
  static NotedPage? _pageOf(List<int> bytes) {
    try {
      return readPage(decodePageBytes(bytes));
    } on Object {
      return null;
    }
  }

  // Keeps, of what the library load read, what this write's decision used:
  // the two JSON files, the page's binder file and the chain parents' files
  // (by their bytes), every binder file (by whether it could be used: present, readable and parsing) and every
  // folder's listing, since a copy in any listed folder can make an id ambiguous.
  void _pruneSources(NotedLibrary library, LibraryPage page, _Chain chain) {
    final s = library.sources;
    if (s == null) return;
    final sep = Platform.pathSeparator;
    final keep = <String>{
      '${dataDir.path}${sep}settings.json',
      '${dataDir.path}${sep}binders.json',
      if (page.location.binder != null) NotedLibrary.binderFilePath(page.location.path),
      // A folder listed both ways: the binder file of the other entry too.
      for (final p in library.pages)
        if (p.path == page.path && p.location.binder != null) NotedLibrary.binderFilePath(p.location.path),
      // And the binder file of each folder a parent is listed in both ways.
      for (final a in chain.pages.skip(1))
        for (final p in library.pages)
          if (a.path != null && p.path == a.path && p.location.binder != null) NotedLibrary.binderFilePath(p.location.path),
      for (final p in chain.pages.skip(1))
        if (p.path != null) p.path!,
      // And the refused files whose headers restrict the page.
      for (final e in s.refused.entries)
        if (e.value.any(_restrictedBy(library, chain).contains)) e.key,
    };
    s.files.removeWhere((path, _) => !keep.contains(path));
  }

  // The ids of every page whose restrictions reach the page of [chain], above a
  // page the server does not serve too ([LibraryPage.restrictedBy]).
  static Set<String> _restrictedBy(NotedLibrary library, _Chain chain) {
    final paths = {for (final p in chain.pages) ?p.path};
    return {
      for (final p in library.pages)
        if (paths.contains(p.path)) ...p.restrictedBy,
    };
  }

  static bool _sameBytes(List<int>? a, List<int>? b) {
    if (a == null || b == null) return a == null && b == null;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  // Under the hold: whether every input of the eligibility decision is as the
  // pre-check read it. True: unchanged. False: a difference. Null: [expired]
  // says the hold is over. A difference is any change that could change which
  // ids are ambiguous for the page or its chain: a binder file's readability,
  // a listing's state, or a new or changed `.canvas` file in any listed folder
  // that can't be used and may carry any id, or reads as (or may be) one of the
  // chain's ids. Only new or changed files are read again.
  Future<bool?> _eligibilityUnchanged(
    NotedLibrary library,
    LibraryPage page,
    _Chain chain,
    bool Function() expired,
  ) async {
    final s = library.sources;
    if (s == null) return false;
    final identity = await LockIdentity.of(dataDir);
    for (final e in s.files.entries.toList()) {
      final now = await NotedLibrary.readSource(identity, e.key);
      if (expired()) return null;
      if (!_sameBytes(now, e.value)) return false;
    }
    for (final e in s.binderUsable.entries.toList()) {
      final now = NotedLibrary.usableBinder(await NotedLibrary.readSource(identity, e.key), s.recordedIds[e.key]) != null;
      if (expired()) return null;
      if (now != e.value) return false;
    }
    final ids = <String>{for (final p in chain.pages) p.id, ?chain.endId, ..._restrictedBy(library, chain)};
    final own = <String>{for (final p in chain.pages) ?p.path};
    for (final e in s.listings.entries.toList()) {
      final (state, names) = await NotedLibrary.listPages(Directory(e.key));
      if (expired()) return null;
      if (state != e.value.state) return false;
      if (state != FolderState.listed) continue;
      for (final (name, sig) in names) {
        // Left alone since the pre-check (same size and modified time): not looked at
        // again. A replacement that keeps both its size and its modified time is a
        // known rare gap (a sync client restoring mtimes).
        final was = e.value.carried[name];
        if (was != null && e.value.stats[name] == sig) continue;
        final bytes = await NotedLibrary.readSource(identity, name);
        if (expired()) return null;
        // The lock file (or a link to it) is not a page file: it counts for nothing.
        final now = bytes == null && await identity.isLockFile(name) ? const FileIds({}) : NotedLibrary.idsOf(name, bytes);
        if (expired()) return null;
        // A file that can't be used and may be any page.
        if (now.unknown) return false;
        // A page of the chain itself, rewritten by another writer: only a
        // change of what it is counts (the write re-reads it and guards it).
        if (own.contains(name)) {
          if (was == null || now != was) return false;
          continue;
        }
        // New or changed, and now (or before) one of the chain's ids.
        if (now.ids.any(ids.contains) || (was != null && was.ids.any(ids.contains))) return false;
      }
    }
    return true;
  }

  // The page's chain for module availability: the page, then its parents in
  // its own folder or binder; and the id the chain ended at, if that page was
  // missing.
  _Chain _viewBelow(LibraryPage page, _Chain above) =>
      _Chain([page.page.meta, ...above.metas], above.pages, above.endId);

  // Whether [page] allows the box type [typeId]: by the library's own strict
  // reading ([LibraryPage.disallowed]: every copy above the page counts, and a
  // page the library refuses for a field that is there twice, which no chain
  // built here reaches), and by the chain. [header]: the page's own header as
  // its bytes hold it now, if not the library's; no when it was moved since.
  bool _typeAllowed(NotedLibrary library, LibraryPage page, String typeId, {PageMeta? header}) =>
      !_moved(page, header) &&
      !page.disallowed.contains(typeId) &&
      effectiveBoxTypeAllowed(
        typeId,
        [header ?? page.page.meta, ..._chain(library, page).metas.skip(1)],
        binder: page.location.binder,
      ).allowed;

  // Whether [header], [page]'s as its bytes hold it now, names another parent
  // than the library's: the chain built here isn't the page's own then.
  static bool _moved(LibraryPage page, PageMeta? header) => header != null && header.parentId != page.page.meta.parentId;

  // Why the steward doesn't reach [page] with [header] as its own header, by the
  // chain as it is now; null if it does.
  AiLinkError? _reachRefusal(NotedLibrary library, LibraryPage page, PageMeta header) {
    final chain = [header, ..._chain(library, page).metas.skip(1)];
    return !_moved(page, header) &&
            stewardReaches(effectiveAiAccess(chain, binder: page.location.binder).value) &&
            !library.isAmbiguous(header.id)
        ? null
        : AiLinkError(AiLinkCode.noBox, stewardNotReachableText);
  }

  _Chain _chain(NotedLibrary library, LibraryPage page) {
    final same = {
      for (final p in library.pages)
        if (_sameTree(p, page)) p.id: p,
    };
    final pages = <LibraryPage>[page];
    final seen = <String>{page.id};
    var at = page.page.meta.parentId;
    String? end;
    while (at != null && seen.add(at)) {
      final m = same[at];
      if (m == null) {
        end = at;
        break;
      }
      pages.add(m);
      at = m.page.meta.parentId;
    }
    return _Chain([for (final p in pages) p.page.meta], pages, end);
  }

  // The new bytes of the page file [bytes] with [content] written into box
  // [boxId], or an [AiLinkCode] to refuse with, or null if the page's parent
  // is not the one [parents] was built for. Every other byte stays.
  Object? _spliced(
    List<int> bytes,
    String boxId,
    String codeId,
    AiWriteMode mode,
    String content,
    String pageId,
    String? parentId,
    List<PageMeta> parents,
    Binder? binder,
    Set<String> off,
    List<(List<PageMeta>, Binder?)> otherViews,
    _Deny? Function(NotedPage page)? docDenied,
    String? expectRevision,
  ) {
    final String text;
    try {
      text = decodePageBytes(bytes);
    } on FormatException {
      return AiLinkCode.saveFailed;
    }
    final NotedPage page;
    try {
      page = readPage(text);
    } on Object {
      return AiLinkCode.saveFailed;
    }
    if (page.meta.id != pageId) return AiLinkCode.noBox;
    if (page.meta.parentId != parentId) return null;
    final box = page.node(boxId);
    if (box is! BoxRecord) return AiLinkCode.noBox;
    if (box.typeId != aiBoxTypeId || isEncrypted(box)) return AiLinkCode.notWritable;
    // The version before any parse of the data.
    if (box.dataVersion != aiWriteVersion) return AiLinkCode.notWritable;
    if (off.contains(box.typeId) ||
        !effectiveBoxTypeAllowed(box.typeId, [page.meta, ...parents], binder: binder).allowed ||
        otherViews.any((v) => !effectiveBoxTypeAllowed(box.typeId, [page.meta, ...v.$1], binder: v.$2).allowed)) {
      return AiLinkCode.notWritable;
    }
    // Sealed in the bytes about to be replaced (sealed since the first check).
    if (sealRefusal(box) case final why?) return _Deny(AiLinkCode.notWritable, why);
    if (box.isConflicted) return AiLinkCode.conflict;
    // A code in the document: its settings as these bytes hold them.
    final denied = docDenied?.call(page);
    if (denied != null) return denied;
    // A recorded version that can't be read here.
    if (blocksAiWrite(box)) return _Deny(AiLinkCode.conflict, aiConflictText(box));
    final json = _aiBoxJson(box);
    if (json == null || json['document'] is! Map) return AiLinkCode.notWritable;
    // The box as these exact bytes hold it, against what the AI read: the
    // replacement guard below swaps these bytes only, so nothing can land
    // between this check and the write.
    if (expectRevision != null) {
      final now = boxContentRevision(json);
      if (now != expectRevision) return _Deny(AiLinkCode.stale, aiStaleText(now));
    }
    // Only `document` changes: the box's settings, every other key and every
    // block the write keeps stay as they are written (invariant 2).
    final aiWrite = AiWrite(connectionId: codeId, content: content, mode: mode);
    // A children field of an unknown shape is kept as it is: refused, not rewritten.
    if (aiWriteRefusal(json, aiWrite) != null) return AiLinkCode.notWritable;
    final next = applyAiWrite(json, aiWrite);
    final device = computerName();
    final String? spliced;
    try {
      spliced = spliceBoxContent(
        text,
        boxId,
        data: encodeKeepingStored(next, box.data!),
        dataVersion: aiWriteVersion,
        snapshotText: noteToMarkdown(next, markAi: true),
        newRev: _newRev(),
        device: device,
        at: device == null ? null : _clock().millisecondsSinceEpoch,
      );
    } on SealedBoxError catch (e) {
      return _Deny(AiLinkCode.notWritable, e.message);
    }
    if (spliced == null) return AiLinkCode.saveFailed;
    return utf8.encode(spliced);
  }

  // The data of an AI box as a JSON object: the one place this class parses box
  // data, after the gate (the type, the data version this server writes, not
  // encrypted, here or in a recorded version, which may revoke a code), else null.
  Map<String, Object?>? _aiBoxJson(BoxRecord box) => stewardBoxIsEncrypted(box) ? null : _boxJson(box, aiBoxTypeId, aiWriteVersion);

  // The data of [box] as a JSON object when it is of [typeId] at [version]
  // and not encrypted; null otherwise. The gate comes before the only decode
  // in this class.
  Map<String, Object?>? _boxJson(BoxRecord box, String typeId, int version) {
    if (box.typeId != typeId || box.dataVersion != version || isEncrypted(box)) return null;
    final raw = box.data;
    if (raw == null) return null;
    try {
      final d = decode(raw);
      return d is Map ? d.cast<String, Object?>() : null;
    } on Object {
      return null;
    }
  }

  // ---------------------------------------------------------------------------
  // the steward (0239, 0241)

  // A steward box found in the library, with its decoded data when this build
  // reads its version and the page and binder allow its type: a box of a type
  // that isn't allowed is never decoded (0111, 0166), nor one marked encrypted
  // (stewardBoxIsEncrypted), so its data is null.
  List<({LibraryPage page, BoxRecord box, StewardBoxData? data})> _stewardBoxes(NotedLibrary library) {
    final out = <({LibraryPage page, BoxRecord box, StewardBoxData? data})>[];
    for (final p in library.pages) {
      if (p.location.binder == null) continue;
      bool? allowed;
      for (final n in p.page.nodes) {
        if (n is! BoxRecord || n.typeId != stewardBoxTypeId) continue;
        StewardBoxData? data;
        final json = (allowed ??= _typeAllowed(library, p, stewardBoxTypeId)) && !stewardBoxIsEncrypted(n) ? _boxJson(n, stewardBoxTypeId, stewardBoxVersion) : null;
        if (json != null) {
          try {
            data = StewardBoxData.decode(json);
          } on FormatException {
            data = null;
          }
        }
        out.add((page: p, box: n, data: data));
      }
    }
    return out;
  }

  // The boxes of [typeId] in binder [binderId], across every folder with that
  // id (B5, N9), each counted once.
  List<({LibraryPage page, BoxRecord box})> _binderBoxes(NotedLibrary library, String binderId, String typeId) {
    final seen = <String>{};
    return [
      for (final p in library.pages)
        if (p.location.binder?.id == binderId)
          for (final n in p.page.nodes)
            if (n is BoxRecord && n.typeId == typeId && seen.add('${p.path}|${p.id}|${n.id}')) (page: p, box: n),
    ];
  }

  // Whether [page] is reached by an Organize code of [binderId]: in that binder,
  // Open or Privileged in effect, not locked, not ambiguous.
  bool _reaches(NotedLibrary library, LibraryPage page, String binderId) =>
      page.location.binder?.id == binderId &&
      stewardReaches(page.access) &&
      !page.locked &&
      !library.isAmbiguous(page.id);

  /// Answers a steward tool [op] with the Organize code [token] while Noted is
  /// closed (0239). Reads are built from the saved files; writes go into the
  /// page files under one hold of the running lock, only when the steward box
  /// allows writes while Noted is closed and the code was approved here under
  /// that setting (B8). [ClosedWriteResult.runningNow]: Noted turned out to be
  /// running, and the caller sends the tool over the link.
  Future<ClosedWriteResult> steward(String token, String op, Map<String, Object?> args) {
    final run = _queue.then((_) async {
      for (var attempt = 0; attempt < 2; attempt++) {
        final r = await _stewardOnce(attempt, token, op, args);
        if (r != null) return r;
      }
      return ClosedWriteResult.response(_error(AiLinkCode.busy));
    });
    _queue = run.then((_) {}, onError: (_) {});
    return run;
  }

  static const Set<String> _stewardReads = {'steward_info', 'list_binder', 'read_inbox'};

  // The steward writes a sealed box refuses (sealRefusal).
  static const Set<String> _stewardSealedOps = {'edit_box', 'edit_flow_box', 'set_box_label'};

  /// A steward read that the running app granted (it checked the code and
  /// its approval): built from the saved files, with the code checked here
  /// again against them. Not logged here (the app logged it).
  Future<AiLinkResponse> stewardReadGranted(String token, String op, Map<String, Object?> args) async {
    if (!_stewardReads.contains(op)) return AiLinkError(AiLinkCode.badRequest);
    final library = await NotedLibrary.load(dataDir);
    final checked = await _stewardCheck(token, op, library);
    if (checked is AiLinkResponse) return checked;
    return _stewardRead(library, checked as _StewardChecked, op, args);
  }

  // Checks [token] as an Organize code against [library] and the store, up to
  // approval and validity. Logs what it refuses once the code is known.
  Future<Object> _stewardCheck(String token, String op, NotedLibrary library) async {
    final parsed = parseAiToken(token);
    if (parsed == null) return _error(AiLinkCode.badCode);
    final f = File('${dataDir.path}${Platform.pathSeparator}$aiAccessFileName');
    final view = await _store();
    if (view == null) {
      return await f.exists()
          ? AiLinkError(AiLinkCode.busy, storeUnreadableText)
          : AiLinkError(AiLinkCode.notApproved, approveInNotedFirst);
    }
    // Binders whose steward is in the binder file (curator stage 1): the code
    // is looked up there, through the effective steward, never in a box.
    final approval = view.stewardApproval(parsed.id);
    final writer = ClosedWriter(dataDir: dataDir, folders: const []);
    final inFile = <String>{};
    for (final loc in library.binders) {
      final b = loc.binder!;
      if (!b.hasStewardMember || !inFile.add(b.id)) continue;
      final stored = b.steward?.data.code(parsed.id);
      // Only a binder that lists the code is evaluated.
      if (stored == null) continue;
      final effective = await _effectiveSteward(library, b.id);
      if (effective is StewardInBinder) {
        final code = effective.code(parsed.id, b.id);
        if (code == null) continue;
        return _stewardVerified(token, op, library, parsed.id, code, effective.data, approval, writer, binderLoc: loc, stewardId: effective.id, view: view);
      }
      if (!stored.boundTo(box: b.steward!.id, binder: b.id)) continue;
      // Blocked or switched off: nothing is granted. steward_info says why,
      // once the code's key matches.
      final ai = stored.toAiCode(local: approval?.asLocalRow, revoked: b.steward!.data.revoked.contains(parsed.id));
      if (!verifyAiCode(token, [ai], _clock()).ok) return _error(AiLinkCode.badCode);
      final why = switch (effective) {
        final StewardBlocked e => AiLinkError(AiLinkCode.busy, _blockedText(e)),
        StewardSwitchedOff() => AiLinkError(AiLinkCode.notWritable, stewardTypeOffText),
        // The settings are in a later folder of this binder, not its first.
        _ => AiLinkError(AiLinkCode.busy, stewardOtherFolderText),
      };
      await _log(writer, ai, AiCodeTarget.binder(b.id), 'steward_$op', why.wireCode);
      if (op == 'steward_info' && approval != null && approval.isApproved) {
        return AiLinkStewardDone({'problem': why.message, 'boxes': const <Object?>[]});
      }
      return why;
    }
    final boxes = _stewardBoxes(library);
    ({LibraryPage page, BoxRecord box, StewardBoxData data, StewardCode code})? hit;
    for (final b in boxes) {
      final c = b.data?.code(parsed.id);
      final binder = b.page.location.binder!.id;
      if (inFile.contains(binder)) continue; // foreign: the binder's steward is in its file
      if (c != null && c.boundTo(box: b.box.id, binder: binder)) {
        hit = (page: b.page, box: b.box, data: b.data!, code: c);
        break;
      }
    }
    if (hit == null) {
      return _error(AiLinkCode.badCode);
    }
    final binderId = hit.page.location.binder!.id;
    // Rule 2: the copies' restrictions for this box apply; a copy that can't
    // be read blocks.
    final effective = await _effectiveSteward(library, binderId);
    var data = hit.data;
    if (effective is StewardInBox) data = effective.apply(hit.box.id, data);
    final ai = hit.code.toAiCode(local: approval?.asLocalRow, revoked: data.revoked.contains(parsed.id));
    final verdict = verifyAiCode(token, [ai], _clock());
    final target = AiCodeTarget.binder(binderId);
    Future<AiLinkError> refuse(AiLinkError e, [String? result]) => _refused(writer, ai, target, 'steward_$op', e, result);

    if (!verdict.ok) {
      if (verdict.failure == AiCodeFailure.expired) return refuse(_error(AiLinkCode.expired));
      return _error(AiLinkCode.badCode);
    }
    if (effective is StewardBlocked) return refuse(AiLinkError(AiLinkCode.busy, _blockedText(effective)));
    if (approval == null || !approval.isApproved) {
      return refuse(AiLinkError(AiLinkCode.notApproved, approveInNotedFirst));
    }
    // Validity, for every tool (N7).
    final two = _binderBoxes(library, binderId, stewardBoxTypeId).length > 1 ||
        _binderBoxes(library, binderId, stewardInboxTypeId).length > 1;
    if (two && op != 'steward_info') return refuse(AiLinkError(AiLinkCode.notWritable, stewardTwoBoxesText));
    if (blocksAiWrite(hit.box)) return refuse(AiLinkError(AiLinkCode.conflict, aiConflictText(hit.box)));
    if (hit.page.locked) return refuse(_error(AiLinkCode.locked));
    if (library.isAmbiguous(hit.page.id)) {
      return refuse(AiLinkError(AiLinkCode.notWritable, ambiguousPageText), aiMcpResultAmbiguous);
    }
    for (final t in [stewardBoxTypeId, stewardInboxTypeId]) {
      if (!_typeAllowed(library, hit.page, t)) {
        return refuse(AiLinkError(AiLinkCode.notWritable, stewardTypeOffText));
      }
    }
    final inboxes = _binderBoxes(library, binderId, stewardInboxTypeId);
    // Two inboxes (two computers inserted before syncing) pick none: only
    // steward_info gets this far with them, and it says so.
    final inbox = inboxes.length == 1 ? inboxes.single : null;
    return _StewardChecked(
      code: hit.code,
      ai: ai,
      approval: approval,
      location: hit.page.location,
      stewardId: hit.box.id,
      data: data,
      binder: binderId,
      inboxPage: inbox?.page,
      inbox: inbox?.box,
      twoBoxes: two,
      view: view,
    );
  }

  // The rest of the check for an Organize code found in the binder file's
  // steward settings ([effective] has every restriction applied): its key and
  // expiry, its approval, and validity. Conflicts, locks and ambiguity count
  // only for the inbox, when a tool touches it (_inboxOf).
  Future<Object> _stewardVerified(
    String token,
    String op,
    NotedLibrary library,
    String codeId,
    StewardCode code,
    StewardBoxData effective,
    StewardApproval? approval,
    ClosedWriter writer, {
    required LibraryLocation binderLoc,
    required String stewardId,
    required AiAccessView view,
  }) async {
    final binder = binderLoc.binder!;
    final ai = code.toAiCode(local: approval?.asLocalRow, revoked: effective.revoked.contains(codeId));
    final verdict = verifyAiCode(token, [ai], _clock());
    final target = AiCodeTarget.binder(binder.id);
    Future<AiLinkError> refuse(AiLinkError e, [String? result]) => _refused(writer, ai, target, 'steward_$op', e, result);

    if (!verdict.ok) {
      if (verdict.failure == AiCodeFailure.expired) return refuse(_error(AiLinkCode.expired));
      return _error(AiLinkCode.badCode);
    }
    if (approval == null || !approval.isApproved) {
      return refuse(AiLinkError(AiLinkCode.notApproved, approveInNotedFirst));
    }
    if (isLockedBinder(binder)) return refuse(_error(AiLinkCode.locked));
    // Two boxes bound to the settings' id (a foreign box doesn't count), or two
    // inboxes.
    final two = _binderBoxes(library, binder.id, stewardBoxTypeId).where((b) => b.box.id == stewardId).length > 1 ||
        _binderBoxes(library, binder.id, stewardInboxTypeId).length > 1;
    if (two && op != 'steward_info') return refuse(AiLinkError(AiLinkCode.notWritable, stewardTwoBoxesText));
    for (final t in [stewardBoxTypeId, stewardInboxTypeId]) {
      if (!effectiveBoxTypeAllowed(t, const [], binder: binder).allowed) {
        return refuse(AiLinkError(AiLinkCode.notWritable, stewardTypeOffText));
      }
    }
    final inboxes = _binderBoxes(library, binder.id, stewardInboxTypeId);
    final inbox = inboxes.length == 1 ? inboxes.single : null;
    return _StewardChecked(
      code: code,
      ai: ai,
      approval: approval,
      location: binderLoc,
      stewardId: stewardId,
      data: effective,
      binder: binder.id,
      inboxPage: inbox?.page,
      inbox: inbox?.box,
      twoBoxes: two,
      view: view,
    );
  }

  // The effective steward of binder [binderId] (rules 1 to 6), from the saved
  // files as they are now: the first listed folder's binder file, every
  // `noted-binder*.json` beside it and the binder file of every other listed
  // folder with that id (rule 2), and every page file of every such folder
  // (rule 3, conflict copies included).
  Future<EffectiveSteward> _effectiveSteward(NotedLibrary library, String binderId) async {
    final identity = await LockIdentity.of(dataDir);
    final locs = [
      for (final l in library.binders)
        if (l.binder!.id == binderId) l,
    ];
    if (locs.isEmpty) return const StewardBlocked(stewardPageUnreadableText);
    final main = locs.first;
    final copies = <StewardCopy>[
      for (final l in locs.skip(1)) StewardCopy.readable(NotedLibrary.binderFilePath(l.path), l.binder!),
      // A listed folder of this binder whose binder file can't be used blocks
      // (rule 2).
      for (final u in library.unusableBinders)
        if (u.binderId == binderId) StewardCopy.unusable(NotedLibrary.binderFilePath(u.path)),
    ];
    // One with no id recorded: what its bytes show; another binder's id
    // doesn't count, anything else blocks. No binder file there: nothing.
    for (final u in library.unusableBinders) {
      if (u.binderId != null) continue;
      final path = NotedLibrary.binderFilePath(u.path);
      // Only a cloud stub of it there: not downloaded, so it blocks.
      final stub = '${u.path}${Platform.pathSeparator}.$binderFileName.icloud';
      if (FileSystemEntity.typeSync(path, followLinks: false) == FileSystemEntityType.notFound) {
        if (FileSystemEntity.typeSync(stub, followLinks: false) != FileSystemEntityType.notFound) {
          copies.add(StewardCopy.unusable(path));
        }
        continue;
      }
      final copy = stewardCopyOf(path, await NotedLibrary.readSource(identity, path));
      final id = copy.binder?.id ?? copy.binderId;
      if (id == null || id == binderId) copies.add(StewardCopy.unusable(path, binderId: id));
    }
    final files = <StewardPageFile>[];
    for (final l in locs) {
      copies.addAll(await NotedLibrary.stewardCopies(identity, l.path));
      files.addAll(
        await NotedLibrary.stewardPageFiles(identity, l.path, (page) {
          final listed = library.page(page.id);
          final chain = [page.meta, if (listed != null) ..._chain(library, listed).metas.skip(1)];
          if (listed != null && (_moved(listed, page.meta) || listed.disallowed.contains(stewardBoxTypeId))) return false;
          return effectiveBoxTypeAllowed(stewardBoxTypeId, chain, binder: l.binder).allowed;
        }),
      );
    }
    return effectiveSteward(binder: main.binder!, copies: copies, files: files);
  }

  // Whether the inbox type is allowed on [page] with [header] as its own
  // header: the header, then the chain above the page (the inbox's own page,
  // which can differ from the steward's).
  bool _inboxTypeAllowed(NotedLibrary library, LibraryPage page, PageMeta header) =>
      _typeAllowed(library, page, stewardInboxTypeId, header: header);

  // The inbox's data, when the inbox resolves at a version this build reads,
  // isn't conflicted and its type is allowed (N8); else the refusal.
  Object _inboxOf(NotedLibrary library, _StewardChecked c) {
    final box = c.inbox;
    final page = c.inboxPage;
    if (box == null || page == null) return AiLinkError(AiLinkCode.noBox, stewardNoInboxText);
    if (!_inboxTypeAllowed(library, page, page.page.meta)) return AiLinkError(AiLinkCode.notWritable, stewardTypeOffText);
    if (box.dataVersion != stewardInboxVersion) return AiLinkError(AiLinkCode.notWritable, stewardNeedsUpdateText);
    if (blocksAiWrite(box)) return AiLinkError(AiLinkCode.conflict, aiConflictText(box));
    final json = _boxJson(box, stewardInboxTypeId, stewardInboxVersion);
    if (json == null) return AiLinkError(AiLinkCode.notWritable, stewardNeedsUpdateText);
    try {
      return StewardInboxData.decode(json);
    } on FormatException {
      return _error(AiLinkCode.notWritable);
    }
  }

  // One try of a steward tool. Null: look again (the page changed under it).
  Future<ClosedWriteResult?> _stewardOnce(int attempt, String token, String op, Map<String, Object?> args) async {
    final library = await NotedLibrary.load(dataDir);
    final checked = await _stewardCheck(token, op, library);
    if (checked is AiLinkResponse) return ClosedWriteResult.response(checked);
    final c = checked as _StewardChecked;
    final writer0 = ClosedWriter(dataDir: dataDir, folders: const []);
    var copyMade = false; // a rollover's archive copy was made or found
    Future<ClosedWriteResult> done(AiLinkResponse r) async {
      final target = AiCodeTarget.binder(c.binder);
      if (r is AiLinkError) return ClosedWriteResult.response(await _refused(writer0, c.ai, target, 'steward_$op', r), copyMade: copyMade);
      await _log(writer0, c.ai, target, 'steward_$op', aiMcpResultOk);
      return ClosedWriteResult.response(r);
    }

    if (_stewardReads.contains(op)) return done(_stewardRead(library, c, op, args));
    final plan = _stewardPlan(library, c, op, args);
    if (plan is AiLinkError) return done(plan);
    // Writes while Noted is closed: only when the steward box allows them, and
    // the code was approved under that (B8).
    if (!c.data.closedWrites) return done(AiLinkError(AiLinkCode.notWritable, stewardClosedOffText));
    if (!c.approval.grantedClosedWrites) return done(AiLinkError(AiLinkCode.notApproved, approveInNotedFirst));
    final first = plan as _StewardPlan;

    // ---- The hold -------------------------------------------------------
    if (beforeHold != null) await beforeHold!(attempt);
    final hold = await LockGate.instance.take(dataDir);
    switch (hold.lockClass) {
      case LockClass.running:
      case LockClass.unusable:
        return ClosedWriteResult.running(hold.lockClass);
      case LockClass.noLockFile:
        return done(AiLinkError(AiLinkCode.busy, openNotedOnceText));
      case LockClass.held:
        break;
    }
    var expired = false;
    var committed = false;
    var timerDue = false; // the limit passed while committed
    void expire() {
      expired = true;
      unawaited(hold.release());
    }

    final elapsed = Stopwatch()..start();
    final timer = Timer(holdLimit, () => committed ? timerDue = true : expire());
    StewardWatch? watch; // of a create or a replace: the files its permission rests on
    DateTime? codeExpires;
    var grantsGone = false;
    bool granted(String folder) => !(grantsGone = grantsStand?.call(folder) == false);
    // As in the replace above: a failed move aside that is tried again.
    void uncommit() {
      committed = false;
      if (timerDue && !expired) expire();
    }

    // [folder] holds the page file about to be written. The time is asked last: no
    // timer fires while the files are compared.
    bool mayCommit(String folder) {
      if (expired) return false;
      if (codeExpires case final until? when !_clock().isBefore(until)) return false;
      if (!granted(folder) || !committed && elapsed.elapsed >= holdLimit) return false;
      committed = true;
      return true;
    }

    // A write that failed: while the commit stands, a file may have changed.
    AiLinkError failed(AiLinkCode code) => committed ? AiLinkError(AiLinkCode.busy, aiPublicationUnsureText) : _error(code);

    Future<Object?> held() async {
      final greeter = greets;
      if (greeter != null && await greeter()) return ClosedWriteResult.running(LockClass.running);
      if (beforeRecheck != null) await beforeRecheck!(attempt);
      if (expired) return _error(AiLinkCode.busy);
      // Every check again, on the files as they are under the hold: the code,
      // its approval, the steward box, reach and the target.
      final again = await NotedLibrary.load(dataDir);
      if (expired) return _error(AiLinkCode.busy);
      final c2 = await _stewardCheck(token, op, again);
      if (c2 is AiLinkResponse) return c2 is AiLinkError ? c2 : _error(AiLinkCode.busy);
      final checked2 = c2 as _StewardChecked;
      if (!checked2.data.closedWrites) return AiLinkError(AiLinkCode.notWritable, stewardClosedOffText);
      if (!checked2.approval.grantedClosedWrites) return AiLinkError(AiLinkCode.notApproved, approveInNotedFirst);
      final p2 = _stewardPlan(again, checked2, op, args, newId: first.newId);
      if (p2 is AiLinkError) return p2;
      final plan2 = p2 as _StewardPlan;
      if (plan2.path != first.path) return null;
      codeExpires = checked2.ai.expires;
      final writer = ClosedWriter(dataDir: dataDir, folders: again.folders)..isGranted = granted;
      final roll = plan2.rollover;
      if (roll != null) {
        // The archive page is the same one the first plan named.
        if (roll.archive.path != first.rollover?.archive.path) return null;
        return _rolloverHeld(
          token: token,
          op: op,
          args: args,
          library: again,
          checked: checked2,
          plan: plan2,
          attempt: attempt,
          alive: () => !expired,
          granted: granted,
          mayCommit: mayCommit,
          abandonCommit: uncommit,
          failed: failed,
          onCopy: () => copyMade = true,
        );
      }
      if (plan2.create) {
        if (beforeReplace != null) await beforeReplace!(attempt);
        final files = watch = StewardWatch(dataDir, again, checked2.binder, folder: checked2.location.path, op: op, args: args);
        final last = await _stewardLastCheck(token, op, args, plan2, null);
        if (last is! _Built) return last;
        await rolloverSeam?.call('create-writer', writer);
        return switch (await writer.createPage(plan2.folder, plan2.newId!, last.bytes, alive: () => !expired, mayCommit: () => files.stands(plan2.library) && mayCommit(plan2.folder), abandonCommit: uncommit)) {
          PageCreate.done => AiLinkStewardDone(last.result),
          PageCreate.taken => attempt == 0 ? null : AiLinkError(AiLinkCode.busy),
          PageCreate.busy => failed(AiLinkCode.busy),
          PageCreate.unconfirmed => AiLinkError(AiLinkCode.busy, aiPublicationUnsureText),
          PageCreate.refused => failed(AiLinkCode.saveFailed),
        };
      }
      final List<int>? bytes;
      try {
        if (beforeRead != null) await beforeRead!(attempt);
        bytes = await NotedLibrary.readSource(await LockIdentity.of(dataDir), plan2.path);
      } on Object {
        return _error(AiLinkCode.noBox);
      }
      if (bytes == null) return _error(AiLinkCode.noBox);
      if (expired) return _error(AiLinkCode.busy);
      if (plan2.build(bytes) case final early when early is! List<int>) return early; // refused, or nothing to write
      // The last check before the replace (B2, B3): the steward page, the store, the target's
      // chain and (for a move) the destination, read once more; the code, its revocation, approval
      // and the steward box's state again on them, and reach on the exact bytes about to be replaced. What it built is published (R-1).
      final files = watch = StewardWatch(dataDir, again, checked2.binder, folder: checked2.location.path, op: op, args: args, target: plan2.path);
      final last = await _stewardLastCheck(token, op, args, plan2, bytes);
      if (last is! _Built) return last;
      if (beforeReplace != null) await beforeReplace!(attempt);
      await rolloverSeam?.call('replace-writer', writer);
      bool may([File? aside]) => files.stands(plan2.library, aside: aside?.path) && mayCommit(File(plan2.path).parent.path);
      return switch (await writer.replacePage(plan2.path, expected: bytes, text: last.bytes, alive: () => !expired, mayCommit: may, mayPublish: may, abandonCommit: uncommit)) {
        PageReplace.done => AiLinkStewardDone(last.result),
        PageReplace.changed => attempt == 0 ? null : _error(AiLinkCode.busy),
        PageReplace.busy || PageReplace.unconfirmed => failed(AiLinkCode.busy),
        PageReplace.refused => failed(AiLinkCode.saveFailed),
      };
    }

    final Object? outcome;
    try {
      outcome = await held();
    } finally {
      timer.cancel();
      await hold.release();
    }
    // A file changed after the last check and nothing was written: look again once.
    if (outcome == null || attempt == 0 && !committed && (watch?.changed ?? false)) return null;
    if (outcome is ClosedWriteResult) return outcome;
    if (grantsGone) return done(AiLinkError(AiLinkCode.busy, committed || copyMade ? localGrantsChangedCopyText : localGrantsChangedText));
    return done(outcome as AiLinkResponse);
  }

  // The steward write's last check, after the target's bytes were read and
  // spliced: a fresh load (the steward page, every chain, the binders) and the
  // store, every check of the code and the plan again, the same target, and
  // the target page still reached by the access its exact [bytes] hold with
  // the chain as it is now. What to publish ([_Built]), or the answer with nothing
  // to write. Null: a rollover goes on, with what it built itself.
  Future<Object?> _stewardLastCheck(String token, String op, Map<String, Object?> args, _StewardPlan plan, List<int>? bytes) async {
    final library = plan.library = await NotedLibrary.load(dataDir);
    final c = await _stewardCheck(token, op, library);
    if (c is AiLinkResponse) return c is AiLinkError ? c : _error(AiLinkCode.busy);
    final checked = c as _StewardChecked;
    if (!checked.data.closedWrites) return AiLinkError(AiLinkCode.notWritable, stewardClosedOffText);
    if (!checked.approval.grantedClosedWrites) return AiLinkError(AiLinkCode.notApproved, approveInNotedFirst);
    final again = _stewardPlan(library, checked, op, args, newId: plan.newId);
    if (again is AiLinkError) return again;
    if ((again as _StewardPlan).path != plan.path) return _error(AiLinkCode.busy);
    Object? built() => switch (again.build(bytes ?? const [])) {
      final List<int> next => (bytes: next, result: again.result),
      final answer => answer,
    };
    if (bytes == null) return plan.create ? built() : null;
    final text = _text(bytes);
    final parsed = text == null ? null : _parse(text);
    // The box as the exact bytes about to be replaced hold it: one sealed
    // since the first check refuses its text, ops and label.
    if (_stewardSealedOps.contains(op) && parsed != null && args['box_id'] is String) {
      final box = parsed.node(args['box_id']! as String);
      if (box is BoxRecord) {
        if (sealRefusal(box) case final why?) return AiLinkError(AiLinkCode.notWritable, why);
      }
    }
    final entry = parsed == null ? null : _inBinder(library, parsed.id, checked.binder);
    final unreached = parsed == null || entry == null ? _error(AiLinkCode.noBox) : _reachRefusal(library, entry, parsed.meta);
    if (plan.checkReach && unreached != null || plan.rollover != null) return plan.checkReach ? unreached : null;
    // A level is asked where the new bytes are built; a rollover asks its own.
    return built();
  }

  // The bytes of [text], keeping a leading byte order mark as it was.
  static String? _text(List<int> bytes) {
    try {
      return decodePageBytes(bytes);
    } on FormatException {
      return null;
    }
  }

  // The page in [text], read through its byte order mark.
  static NotedPage? _parse(String text) {
    try {
      return readPage(text);
    } on Object {
      return null;
    }
  }

  // What a steward write changes: the file, and how its new bytes are built
  // from the bytes read under the hold (every check on the page again there).
  Object _stewardPlan(NotedLibrary library, _StewardChecked c, String op, Map<String, Object?> args, {String? newId}) {
    String? str(String k) => args[k] is String ? args[k]! as String : null;
    LibraryPage? reachable(String? id) {
      if (id == null) return null;
      final p = library.page(id);
      return p != null && p.path != null && _reaches(library, p, c.binder) ? _inBinder(library, id, c.binder) ?? p : null;
    }

    final notReachable = AiLinkError(AiLinkCode.noBox, stewardNotReachableText);
    final device = computerName();
    final at = device == null ? null : _clock().millisecondsSinceEpoch;

    // The inbox record with [change] applied, as a plan.
    Object inboxPlan(
      Object? Function(StewardInboxData inbox) change,
      Map<String, Object?> result, {
      String? id,
      bool adds = false,
    }) {
      final inbox = _inboxOf(library, c);
      if (inbox is AiLinkError) return inbox;
      final page = c.inboxPage!;
      final probe = change(inbox as StewardInboxData);
      if (probe is AiLinkError) return probe;
      return _StewardPlan(
        path: page.path!,
        result: result,
        newId: id,
        checkReach: false,
        build: (bytes) {
          final text = _text(bytes);
          final parsed = text == null ? null : _parse(text);
          final box = parsed?.node(c.inbox!.id);
          if (text == null || parsed == null || box is! BoxRecord) return _error(AiLinkCode.noBox);
          if (!_inboxTypeAllowed(library, page, parsed.meta)) return AiLinkError(AiLinkCode.notWritable, stewardTypeOffText);
          if (blocksAiWrite(box)) return AiLinkError(AiLinkCode.conflict, aiConflictText(box));
          final json = _boxJson(box, stewardInboxTypeId, stewardInboxVersion);
          if (json == null) return AiLinkError(AiLinkCode.notWritable, stewardNeedsUpdateText);
          final now = change(StewardInboxData.decode(json));
          if (now is! StewardInboxData) return now ?? _error(AiLinkCode.notWritable);
          // Only an added entry is held to the cap; a status change never is.
          if (adds && now.openBytes > stewardInboxMaxBytes) return AiLinkError(AiLinkCode.notWritable, stewardInboxFullText);
          final String? out;
          try {
            out = spliceBoxContent(
              text,
              box.id,
              data: encodeKeepingStored(now.json, box.data!),
              dataVersion: stewardInboxVersion,
              snapshotText: stewardInboxSnapshot(now),
              newRev: _newRev(),
              device: device,
              at: at,
            );
          } on SealedBoxError catch (e) {
            return AiLinkError(AiLinkCode.notWritable, e.message);
          }
          return out == null ? _error(AiLinkCode.saveFailed) : utf8.encode(out);
        },
      );
    }

    switch (op) {
      case 'add_inbox_entry':
      case 'request_delete':
        if (op == 'add_inbox_entry' && str('type') == 'delete_request') {
          return AiLinkError(AiLinkCode.badRequest, 'Use request_delete to ask for a delete.');
        }
        final text = op == 'request_delete' ? (str('reason') ?? '') : (str('text') ?? '');
        if (text.isEmpty) return AiLinkError(AiLinkCode.badRequest, 'The entry needs text.');
        if (text.length > stewardEntryMaxChars) return AiLinkError(AiLinkCode.badRequest, 'The entry is longer than 20,000 characters.');
        String source = str('source') ?? '';
        if (op == 'request_delete') {
          final target = reachable(str('page_id'));
          if (target == null) return notReachable;
          final boxId = str('box_id');
          if (boxId != null && target.page.node(boxId) == null) return notReachable;
          source = boxId == null ? 'page:${target.id}' : 'page:${target.id} box:$boxId';
        }
        final id = newId ?? _newRev();
        final entry = StewardEntry.bySteward(
          id: id,
          code: c.code.id,
          label: c.code.label,
          text: text,
          type: op == 'request_delete' ? 'delete_request' : (str('type') ?? 'finding'),
          commitment: str('commitment') ?? 'none',
          reason: str('reason') ?? '',
          source: source,
          created: _clock(),
        );
        return inboxPlan((inbox) => inbox.withEntry(entry), {'entry': id}, id: id, adds: true);
      case 'update_inbox_entry':
        final id = str('entry_id');
        final status = str('status');
        if (id == null || (status != 'filed' && status != 'dismissed')) {
          return AiLinkError(AiLinkCode.badRequest, 'update_inbox_entry needs entry_id and status "filed" or "dismissed".');
        }
        ({String page, String? box})? filed;
        if (status == 'filed') {
          final p = reachable(str('page_id'));
          if (p == null) return notReachable;
          filed = (page: p.id, box: str('box_id'));
        }
        return inboxPlan((inbox) {
          final e = inbox.findEntry(id);
          if (e == null || !e.isFor(c.code.id)) return AiLinkError(AiLinkCode.noBox, 'No such entry for this steward.');
          return inbox.withStatus(id, status!, filed: filed);
        }, {'entry': id});
      case 'create_box':
      case 'edit_box':
      case 'move_box':
      case 'create_flow_box':
      case 'edit_flow_box':
      case 'create_ai_box':
      case 'set_box_label':
        final page = reachable(str('page_id'));
        if (page == null) return notReachable;
        return _boxPlan(library, c, op, page, args, newId: newId, device: device, at: at);
      case 'rollover_box':
        final page = reachable(str('page_id'));
        if (page == null) return notReachable;
        return _rolloverPlan(library, c, page, args, reachable, device: device);
      case 'rename_page':
        final page = reachable(str('page_id'));
        final title = str('title');
        if (page == null) return notReachable;
        if (title == null) return AiLinkError(AiLinkCode.badRequest, 'rename_page needs a title.');
        return _StewardPlan(
          path: page.path!,
          result: {'page': page.id},
          build: (bytes) {
            final text = _text(bytes);
            final parsed = text == null ? null : _parse(text);
            if (text == null || parsed == null || parsed.id != page.id) return _error(AiLinkCode.noBox);
            final out = spliceMetaFields(text, (m) => m.withTitle(title));
            return out == null ? _error(AiLinkCode.saveFailed) : utf8.encode(out);
          },
        );
      case 'set_page_layout':
        final page = reachable(str('page_id'));
        if (page == null) return notReachable;
        if (str('layout') != 'managed') return AiLinkError(AiLinkCode.badRequest, stewardLayoutFreeText);
        final chain = _chain(library, page);
        // Filled in by every try of the build, so the one that commits decides.
        final answer = <String, Object?>{'page': page.id};
        return _StewardPlan(
          path: page.path!,
          result: answer,
          build: (bytes) {
            final text = _text(bytes);
            final parsed = text == null ? null : _parse(text);
            if (text == null || parsed == null || parsed.id != page.id) return _error(AiLinkCode.noBox);
            // The header just read, not the library's: a restriction written since.
            final adoption = adoptIntoManaged(parsed, (b) => _adoptVerdict(b, parsed, page, chain, c));
            answer
              ..clear()
              ..addAll(adoption.answer(page.id));
            // Already managed: nothing changes, nothing is written, the answer is done.
            if (parsed.meta.isManaged) return AiLinkStewardDone(Map.of(answer));
            // The header and the records that change; every other byte stays.
            String? out = spliceMetaFields(text, (m) => m.withManaged(true));
            for (final r in adoption.changed) {
              if (out == null) break;
              out = spliceBoxRecord(out, r.id, (_) => r);
            }
            return out == null ? _error(AiLinkCode.saveFailed) : utf8.encode(out);
          },
        );
      case 'move_page':
        return _movePlan(library, c, str('page_id'), str('parent_id'), reachable);
      case 'create_page':
        final parentId = str('parent_id');
        final title = str('title') ?? '';
        final parent = parentId == null ? null : reachable(parentId);
        if (parentId != null && parent == null) return notReachable;
        // A top-level page inherits the binder's access: never in a Guarded
        // binder (B6).
        if (parentId == null && !stewardReaches(effectiveAiAccess(const [], binder: c.location.binder).value)) {
          return notReachable;
        }
        final folder = (parent?.location ?? c.location).path;
        final id = newId ?? newPageIdForTest?.call() ?? _newRev();
        final order = stewardNextOrder([
          for (final p in library.pages)
            if (p.location.binder?.id == c.binder && p.page.meta.parentId == parentId) p.page.meta.order,
        ]);
        // Managed from its first bytes, so what a steward writes there never overlaps (0255).
        final page = NotedPage.create(PageMeta.create(id: id, parentId: parentId, title: title, order: order).withManaged(true));
        return _StewardPlan(
          path: '$folder${Platform.pathSeparator}$id${ClosedWriter.pageExtension}',
          folder: folder,
          create: true,
          newId: id,
          result: {'page': id},
          build: (_) => utf8.encode(writePage(page)),
        );
    }
    return AiLinkError(AiLinkCode.badRequest, 'Unknown steward tool.');
  }

  // The binder entry of page [id] (a folder listed both ways has two entries).
  LibraryPage? _inBinder(NotedLibrary library, String id, String binderId) {
    for (final p in library.pages) {
      if (p.id == id && p.location.binder?.id == binderId) return p;
    }
    return null;
  }

  // create_box, edit_box and move_box on [page].
  Object _boxPlan(
    NotedLibrary library,
    _StewardChecked c,
    String op,
    LibraryPage page,
    Map<String, Object?> args, {
    String? newId,
    String? device,
    int? at,
  }) {
    String? str(String k) => args[k] is String ? args[k]! as String : null;
    double? dbl(String k) {
      final v = args[k];
      return v is num ? v.toDouble() : (v is String ? double.tryParse(v) : null);
    }
    if (op == 'create_box' || op == 'create_flow_box' || op == 'create_ai_box' || op == 'move_box') {
      final bad = stewardBoundsError(x: dbl('x'), y: dbl('y'), width: dbl('width'), height: dbl('height'));
      if (bad != null) return AiLinkError(AiLinkCode.badRequest, bad);
      if (str('area') != null && LayoutArea.parse(str('area')) == null) {
        return AiLinkError(AiLinkCode.badRequest, 'area must be "full", "main" or "side".');
      }
    }
    // On a managed page the new box goes to this area (main by default), and `y`
    // only hints at its place in the flow (`x` is ignored).
    final area = LayoutArea.parse(str('area'));
    // A label (task 6): set with a create or an edit in the same write, or
    // alone (set_box_label). A new box is the steward's at Organize; an
    // existing one needs Organize in it, checked on the bytes.
    final labelArg = args['label'] == null ? null : stewardLabelArg(args['label']);
    if (labelArg != null && !labelArg.ok) return AiLinkError(AiLinkCode.badRequest, stewardLabelArgText);
    if (op == 'move_box' && labelArg != null) return AiLinkError(AiLinkCode.badRequest, 'move_box takes no label.');
    if (op == 'set_box_label' && labelArg == null) return AiLinkError(AiLinkCode.badRequest, stewardLabelArgText);
    // [record] with the label asked for, if any.
    BoxRecord labelled(BoxRecord record) => labelArg == null ? record : record.withLabel(labelArg.label);
    final chain = _chain(library, page);
    final rawOps = args['ops'];
    final ops = rawOps is List ? List<Object?>.of(rawOps) : null;
    // A flow op list (checked to be one below for the flow ops).
    final List<Object?> flowOps = ops ?? const [];
    if (op == 'create_flow_box' || op == 'edit_flow_box') {
      if (ops == null) return AiLinkError(AiLinkCode.badRequest, 'A flow box is written with ops, a list.');
      // A proposal is filed by the running app only.
      if (flowOps.any((o) => o is Map && o['op'] == 'propose')) return AiLinkError(AiLinkCode.notWritable, stewardProposeClosedText);
      if (args.containsKey('content')) return AiLinkError(AiLinkCode.badRequest, 'A flow box takes ops, not content.');
      final mode = args['mode'];
      if (mode != null && mode != 'ops') return AiLinkError(AiLinkCode.badRequest, 'A flow box takes no mode (or "ops").');
    }
    if (op == 'create_flow_box') {
      if (!_typeAllowed(library, page, flowTypeId)) return _error(AiLinkCode.notWritable);
      final view = str('view') ?? FlowView.roadmap.value;
      final probe = stewardNewFlowData(flowOps, code: c.code.id, view: view, stewardId: c.stewardId);
      if (probe is FlowOpError) return AiLinkError(AiLinkCode.badRequest, probe.message);
      final id = newId ?? _newRev();
      return _StewardPlan(
        path: page.path!,
        newId: id,
        result: {'page': page.id, 'box': id},
        build: (bytes) {
          final text = _text(bytes);
          final parsed = text == null ? null : _parse(text);
          if (text == null || parsed == null || parsed.id != page.id) return _error(AiLinkCode.noBox);
          // The header just read, not the library's: a restriction written since.
          if (!_typeAllowed(library, page, flowTypeId, header: parsed.meta)) return _error(AiLinkCode.notWritable);
          final made = stewardNewFlowData(flowOps, code: c.code.id, view: view, stewardId: c.stewardId);
          if (made is! FlowOpsApplied) return _error(AiLinkCode.saveFailed);
          final record = _managedNew(
            parsed,
            BoxRecord.create(
              id: id,
              typeId: flowTypeId,
              dataVersion: flowDataVersion,
              bounds: _newBoxBounds(parsed, x: dbl('x'), y: dbl('y'), width: dbl('width') ?? 720, height: dbl('height') ?? 420),
              data: RawJson.encode(made.data.toJson()),
              snapshotText: flowSnapshot(made.data),
              rev: _newRev(),
              device: device,
              at: at,
            ),
            area,
            dbl('y'),
          );
          final out = spliceAppendNode(text, labelled(record));
          return out == null ? _error(AiLinkCode.saveFailed) : utf8.encode(out);
        },
      );
    }
    if (op == 'create_ai_box') {
      // An AI box starts empty; a steward never writes its content.
      if (args['content'] != null || args['ops'] != null || args['view'] != null) {
        return AiLinkError(AiLinkCode.badRequest, stewardAiStartsEmptyText);
      }
      if (!_typeAllowed(library, page, aiBoxTypeId)) return _error(AiLinkCode.notWritable);
      final id = newId ?? _newRev();
      return _StewardPlan(
        path: page.path!,
        newId: id,
        result: {'page': page.id, 'box': id},
        build: (bytes) {
          final text = _text(bytes);
          final parsed = text == null ? null : _parse(text);
          if (text == null || parsed == null || parsed.id != page.id) return _error(AiLinkCode.noBox);
          // The header just read, not the library's: a restriction written since.
          if (!_typeAllowed(library, page, aiBoxTypeId, header: parsed.meta)) return _error(AiLinkCode.notWritable);
          final data = stewardNewAiData(c.code.id, stewardId: c.stewardId);
          final record = _managedNew(
            parsed,
            BoxRecord.create(
              id: id,
              typeId: aiBoxTypeId,
              dataVersion: stewardNewAiDataVersion,
              bounds: _newBoxBounds(parsed, x: dbl('x'), y: dbl('y'), width: dbl('width') ?? 360, height: dbl('height') ?? 160),
              data: RawJson.encode(data),
              snapshotText: '',
              rev: _newRev(),
              device: device,
              at: at,
            ),
            area,
            dbl('y'),
          );
          final out = spliceAppendNode(text, labelled(record));
          return out == null ? _error(AiLinkCode.saveFailed) : utf8.encode(out);
        },
      );
    }
    if (op == 'create_box') {
      final content = str('content') ?? '';
      if (!_typeAllowed(library, page, 'noted.note')) return _error(AiLinkCode.notWritable);
      final id = newId ?? _newRev();
      return _StewardPlan(
        path: page.path!,
        newId: id,
        result: {'page': page.id, 'box': id},
        build: (bytes) {
          final text = _text(bytes);
          final parsed = text == null ? null : _parse(text);
          if (text == null || parsed == null || parsed.id != page.id) return _error(AiLinkCode.noBox);
          // The header just read, not the library's: a restriction written since.
          if (!_typeAllowed(library, page, 'noted.note', header: parsed.meta)) return _error(AiLinkCode.notWritable);
          final data = stewardNewNoteData(content, code: c.code.id, stewardId: c.stewardId);
          final record = _managedNew(
            parsed,
            BoxRecord.create(
              id: id,
              typeId: 'noted.note',
              dataVersion: 1,
              bounds: _newBoxBounds(parsed, x: dbl('x'), y: dbl('y'), width: dbl('width') ?? 360, height: 40),
              data: RawJson.encode(data),
              snapshotText: noteSnapshotText(data),
              rev: _newRev(),
              device: device,
              at: at,
            ),
            area,
            dbl('y'),
            // The app measures the real height when it opens the page.
            noteMarkdown: content,
          );
          final out = spliceAppendNode(text, labelled(record));
          return out == null ? _error(AiLinkCode.saveFailed) : utf8.encode(out);
        },
      );
    }
    final boxId = str('box_id');
    if (boxId == null) return AiLinkError(AiLinkCode.badRequest, 'The tool needs box_id.');
    Object? boxRefusal(NotedPage parsed) {
      final box = parsed.node(boxId);
      if (box is! BoxRecord) return _error(AiLinkCode.noBox);
      if (_writableRefusal(box, parsed, page, chain) case final why?) return why;
      // A sealed box's text, ops and label can't change; a move is geometry,
      // decided by the steward's level in it (none: its levels are inert).
      if (op != 'move_box') {
        if (sealRefusal(box) case final why?) return AiLinkError(AiLinkCode.notWritable, why);
      }
      if (op == 'set_box_label') return null;
      if (op == 'edit_box' && box.typeId == flowTypeId) return AiLinkError(AiLinkCode.badRequest, stewardFlowNeedsOpsText);
      if (op == 'edit_flow_box' && box.typeId == 'noted.note') return AiLinkError(AiLinkCode.badRequest, stewardOpsOnNoteText);
      if (op == 'edit_box' && box.typeId != 'noted.note') return _error(AiLinkCode.notWritable);
      if (op == 'edit_flow_box' && box.typeId != flowTypeId) return _error(AiLinkCode.notWritable);
      return null;
    }

    final pre = boxRefusal(page.page);
    if (pre != null) return pre;
    // The label asked for, on [out] (the page text after the edit, if any),
    // after the Organize check on the box as [parsed] holds it. Header only:
    // `rev`, `data` and `text` stay.
    Object labelOn(String out, NotedPage parsed) {
      if (labelArg == null) return utf8.encode(out);
      final box = parsed.node(boxId)! as BoxRecord;
      final json = _boxJson(box, box.typeId, box.dataVersion);
      final why = stewardLabelRefusal(
        json == null ? null : grantingSettings(box, settingsOfData(json)),
        c.code.id,
        confirmedHere: c.confirmedAt(page.id, boxId),
        typeId: box.typeId,
        steward: c.ref,
      );
      if (why == stewardAutoCommitUnconfirmed) return AiLinkError(AiLinkCode.notApproved, approveInNotedFirst);
      if (why != null) return AiLinkError(AiLinkCode.notPermitted, why);
      final String? next;
      try {
        next = spliceBoxLabel(out, boxId, labelArg.label);
      } on SealedBoxError catch (e) {
        return AiLinkError(AiLinkCode.notWritable, e.message);
      }
      return next == null ? _error(AiLinkCode.saveFailed) : utf8.encode(next);
    }

    if (op == 'set_box_label') {
      return _StewardPlan(
        path: page.path!,
        result: {'page': page.id, 'box': boxId, 'label': labelArg!.label?.name ?? 'none'},
        build: (bytes) {
          final text = _text(bytes);
          final parsed = text == null ? null : _parse(text);
          if (text == null || parsed == null) return _error(AiLinkCode.noBox);
          final refused = boxRefusal(parsed);
          if (refused != null) return refused;
          return labelOn(text, parsed);
        },
      );
    }
    if (op == 'move_box') {
      final x = dbl('x'), y = dbl('y');
      if (area == null && (x == null || y == null)) {
        return AiLinkError(AiLinkCode.badRequest, 'move_box needs x and y, or an area for a box the layout places.');
      }
      return _StewardPlan(
        path: page.path!,
        result: {'page': page.id, 'box': boxId},
        build: (bytes) {
          final text = _text(bytes);
          final parsed = text == null ? null : _parse(text);
          if (text == null || parsed == null) return _error(AiLinkCode.noBox);
          final refused = boxRefusal(parsed);
          if (refused != null) return refused;
          final moved = parsed.node(boxId)! as BoxRecord;
          // Moving or resizing a box needs Organize in it.
          if (_moveLevelRefusal(moved, page, c) case final why?) return why;
          // A box the layout places keeps its layout: `area` and the `y` hint set its
          // column and its place in the flow, nothing else moves, and a new
          // revision keeps an older build from reverting it. Its x and size are the
          // layout's.
          if (parsed.meta.isManaged && moved.layout != null) {
            final placed = placeManagedMove(parsed, moved, area: area, hintY: y);
            final out = placed == null ? null : spliceBoxRecord(text, boxId, (_) => placed);
            return out == null ? _error(AiLinkCode.saveFailed) : utf8.encode(out);
          }
          // A held box on a managed page with `area` is brought into the layout:
          // the area as asked, its place from `y` or its own, a new revision.
          // The steward names the box, so this may replace a malformed layout.
          if (parsed.meta.isManaged && area != null) {
            final placed = placeManagedHeld(parsed, moved, area: area, hintY: y);
            final out = spliceBoxRecord(text, boxId, (_) => placed);
            return out == null ? _error(AiLinkCode.saveFailed) : utf8.encode(out);
          }
          if (x == null || y == null) return AiLinkError(AiLinkCode.badRequest, stewardMoveNeedsXyText);
          final old = moved.bounds;
          final out = spliceNodeBounds(text, boxId, Bounds(x, y, dbl('width') ?? old.width, dbl('height') ?? old.height));
          return out == null ? _error(AiLinkCode.saveFailed) : utf8.encode(out);
        },
      );
    }
    if (op == 'edit_flow_box') {
      return _StewardPlan(
        path: page.path!,
        result: {'page': page.id, 'box': boxId},
        build: (bytes) {
          final text = _text(bytes);
          final parsed = text == null ? null : _parse(text);
          if (text == null || parsed == null) return _error(AiLinkCode.noBox);
          final refused = boxRefusal(parsed);
          if (refused != null) return refused;
          final box = parsed.node(boxId)! as BoxRecord;
          final json = _boxJson(box, flowTypeId, flowDataVersion);
          if (json == null) return _error(AiLinkCode.notWritable);
          final FlowData data;
          try {
            data = FlowData.fromJson(json);
          } on FormatException {
            return _error(AiLinkCode.notWritable);
          }
          // The ops on these bytes: malformed, an id in use or an expect that
          // no longer holds is a bad request; rights are checked after.
          final bad = stewardFlowOpsError(data, flowOps);
          if (bad != null) return AiLinkError(AiLinkCode.badRequest, bad);
          final write = StewardWrite(content: '', mode: StewardWriteMode.append, code: c.code.id, ops: flowOps);
          final why = stewardRefusalFor(flowTypeId, json, c.code.id, write, confirmedHere: c.confirmedAt(page.id, boxId), steward: c.ref);
          if (why == stewardAutoCommitUnconfirmed) return AiLinkError(AiLinkCode.notApproved, approveInNotedFirst);
          if (why != null) return AiLinkError(AiLinkCode.notPermitted, why);
          final next = applyStewardFlowWrite(data, write);
          if (next is! FlowOpsApplied) return AiLinkError(AiLinkCode.badRequest, (next as FlowOpError).message);
          final String? out;
          try {
            out = spliceBoxContent(
              text,
              boxId,
              data: encodeKeepingStored(next.data.toJson(), box.data!),
              dataVersion: flowDataVersion,
              snapshotText: flowSnapshot(next.data),
              newRev: _newRev(),
              device: device,
              at: at,
            );
          } on SealedBoxError catch (e) {
            return AiLinkError(AiLinkCode.notWritable, e.message);
          }
          return out == null ? _error(AiLinkCode.saveFailed) : labelOn(out, parsed);
        },
      );
    }
    final mode = StewardWriteMode.fromWire(str('mode'));
    if (mode == null) return AiLinkError(AiLinkCode.badRequest, 'mode must be "append" or "replace".');
    final content = str('content') ?? '';
    final noteResult = <String, Object?>{'page': page.id, 'box': boxId};
    return _StewardPlan(
      path: page.path!,
      result: noteResult,
      build: (bytes) {
        final text = _text(bytes);
        final parsed = text == null ? null : _parse(text);
        if (text == null || parsed == null) return _error(AiLinkCode.noBox);
        final refused = boxRefusal(parsed);
        if (refused != null) return refused;
        final box = parsed.node(boxId)! as BoxRecord;
        final json = _boxJson(box, 'noted.note', 1);
        if (json == null || json['document'] is! Map) return _error(AiLinkCode.notWritable);
        final why = stewardEditRefusal(json, c.code.id, mode, confirmedHere: c.confirmedAt(page.id, boxId), steward: c.ref);
        if (why == stewardAutoCommitUnconfirmed) return AiLinkError(AiLinkCode.notApproved, approveInNotedFirst);
        if (why == stewardReplaceChangedText && (BoxSettings.read(settingsOfData(json))?.replacesOthers(c.ref) ?? false)) {
          return AiLinkError(AiLinkCode.notPermitted, stewardCorrectionClosedText);
        }
        if (why != null) return AiLinkError(AiLinkCode.notPermitted, why);
        final expect = mode == StewardWriteMode.replace ? str(stewardExpectRevisionKey) : null;
        if (expect != null && expect != boxContentRevision(json)) {
          return AiLinkError(AiLinkCode.stale, aiStaleText(boxContentRevision(json)));
        }
        final noteWrite = StewardWrite(content: content, mode: mode, code: stewardWriteCode(settingsOfData(json), c.ref, c.code.id));
        // A children field of an unknown shape is kept as it is: refused, not rewritten.
        if (stewardNoteWriteRefusal(json, noteWrite) != null) return _error(AiLinkCode.notWritable);
        final next = applyStewardNoteWrite(json, noteWrite);
        final String? out;
        try {
          out = spliceBoxContent(
            text,
            boxId,
            data: encodeKeepingStored(next, box.data!),
            dataVersion: 1,
            snapshotText: noteSnapshotText(next),
            newRev: _newRev(),
            device: device,
            at: at,
          );
        } on SealedBoxError catch (e) {
          return AiLinkError(AiLinkCode.notWritable, e.message);
        }
        // A write to a box now over its size limit says so (task 8).
        final written = out == null ? null : _parse(out)?.node(boxId);
        // Set from every try, so the one that commits decides.
        if (written is BoxRecord && rolloverDue(written)) {
          noteResult['rollover_due'] = true;
        } else {
          noteResult.remove('rollover_due');
        }
        return out == null ? _error(AiLinkCode.saveFailed) : labelOn(out, parsed);
      },
    );
  }

  // Where a new box goes on [parsed]: at [x], [y] when given, else at the
  // boxes' left edge below the lowest one (40, 40 on an empty page).
  // [record] as a new box of the managed page [parsed]: its layout (in [area],
  // main by default, placed by the `y` hint) and the first free place below
  // every box in its columns, so nothing else moves. A note's height is an
  // estimate (the app measures it at open). Other pages: [record] as it is.
  static BoxRecord _managedNew(
    NotedPage parsed,
    BoxRecord record,
    LayoutArea? area,
    double? hintY, {
    String? noteMarkdown,
  }) {
    if (!parsed.meta.isManaged) return record;
    final a = area ?? LayoutArea.main;
    final p = placeManagedNew(
      parsed,
      area: a,
      height: noteMarkdown == null ? record.bounds.height : estimateNoteHeight(noteMarkdown, a.width),
      hintY: hintY,
      estimated: noteMarkdown != null,
    );
    return record.withRawLayout(p.layout.toRaw()).withBounds(p.bounds);
  }

  // Why the steward's box write can't touch [box] of [parsed] at all: it is
  // encrypted, not supported, conflicted, or its type is disallowed on the page
  // as the bytes hold it. Null: it can. A recorded version's mark is a conflict first.
  AiLinkError? _writableRefusal(BoxRecord box, NotedPage parsed, LibraryPage page, _Chain chain) {
    if (isEncryptedBox(box) || !isSupportedBox(box, page.disallowed)) return _error(AiLinkCode.notWritable);
    if (_moved(page, parsed.meta) ||
        !effectiveBoxTypeAllowed(box.typeId, [parsed.meta, ...chain.metas.skip(1)], binder: page.location.binder).allowed) {
      return _error(AiLinkCode.notWritable);
    }
    if (blocksAiWrite(box)) return AiLinkError(AiLinkCode.conflict, aiConflictText(box));
    return isEncrypted(box) ? _error(AiLinkCode.notWritable) : null;
  }

  // Whether [box]'s data reads as its module reads it ([boxDataReads]). Decoded
  // only by [_boxJson], after the type and version gate; an image or a file box
  // reads whatever it holds.
  bool _dataReads(BoxRecord box) {
    if (box.typeId == 'noted.image' || box.typeId == 'noted.file') return true;
    final json = _boxJson(box, box.typeId, box.dataVersion);
    return json != null && boxDataReads(box.typeId, json);
  }

  // Moving or resizing [box] needs Organize in it, confirmed on this machine
  // (a sealed box's levels grant nothing). Null: allowed.
  AiLinkError? _moveLevelRefusal(BoxRecord box, LibraryPage page, _StewardChecked c) {
    // A box whose data doesn't read the way its module reads it is not moved, as the app refuses it.
    if (!_dataReads(box)) return _error(AiLinkCode.notWritable);
    final json = _boxJson(box, box.typeId, box.dataVersion);
    final why = stewardMoveRefusal(
      json == null ? null : grantingSettings(box, settingsOfData(json)),
      c.code.id,
      confirmedHere: c.confirmedAt(page.id, box.id),
      typeId: box.typeId,
      steward: c.ref,
    );
    if (why == stewardAutoCommitUnconfirmed) return AiLinkError(AiLinkCode.notApproved, approveInNotedFirst);
    return why == null ? null : AiLinkError(AiLinkCode.notPermitted, why);
  }

  // What `move_box` would say to [box] now, and so what `set_page_layout` may
  // bring into the layout: one predicate for both tools.
  AdoptVerdict _adoptVerdict(BoxRecord box, NotedPage parsed, LibraryPage page, _Chain chain, _StewardChecked c) {
    final why = _writableRefusal(box, parsed, page, chain) ?? _moveLevelRefusal(box, page, c);
    if (why == null) return AdoptVerdict.adoptable;
    return why.code == AiLinkCode.notApproved ? AdoptVerdict.unconfirmed : AdoptVerdict.refused;
  }

  static Bounds _newBoxBounds(NotedPage parsed, {double? x, double? y, required double width, required double height}) {
    var bottom = 0.0;
    var left = double.infinity;
    for (final n in parsed.nodes) {
      if (n is! BoxRecord) continue;
      if (n.bounds.bottom > bottom) bottom = n.bounds.bottom;
      if (n.bounds.x < left) left = n.bounds.x;
    }
    return Bounds(
      x ?? (left.isFinite ? left : 40),
      y ?? (parsed.nodes.whereType<BoxRecord>().isEmpty ? 40 : bottom + 24),
      width,
      height,
    );
  }

  // move_page: same binder, no loop, every descendant reachable and readable,
  // never loosening (N4); only the moved page's parent and order change, and
  // no sibling is written (B3).
  Object _movePlan(
    NotedLibrary library,
    _StewardChecked c,
    String? pageId,
    String? parentId,
    LibraryPage? Function(String? id) reachable,
  ) {
    final notReachable = AiLinkError(AiLinkCode.noBox, stewardNotReachableText);
    final page = reachable(pageId);
    if (page == null) return notReachable;
    final parent = parentId == null ? null : reachable(parentId);
    if (parentId != null && parent == null) return notReachable;
    final inBinder = {
      for (final p in library.pages)
        if (p.location.binder?.id == c.binder) p.id: p,
    };
    String? parentOf(String id) => inBinder[id]?.page.meta.parentId;
    if (stewardMoveCycles(page.id, parentId, parentOf)) {
      return AiLinkError(AiLinkCode.notPermitted, 'A page can\'t move under itself.');
    }
    final descendants = stewardDescendants(page.id, (id) => [
      for (final p in inBinder.values)
        if (p.page.meta.parentId == id) p.id,
    ]);
    for (final d in descendants) {
      final p = inBinder[d];
      if (p == null || !_reaches(library, p, c.binder)) {
        return AiLinkError(AiLinkCode.notPermitted, 'A page under it is not reachable, so it can\'t be moved.');
      }
    }
    // The chains before and after: the moved page's new parent chain.
    List<PageMeta> chainOf(String id, {required bool after}) {
      final out = <PageMeta>[];
      final seen = <String>{};
      String? at = id;
      while (at != null && seen.add(at)) {
        var m = inBinder[at]?.page.meta;
        if (m == null) break;
        // The header as moved: a chain that ends at a recorded parent is not whole.
        if (after && at == page.id) m = m.withParent(parentId);
        out.add(m);
        at = m.parentId;
      }
      return out;
    }

    final binder = page.location.binder;
    // Every type the chains or the binder name, not a fixed list (N3).
    Set<String> typesOf(List<PageMeta> chain) => {
      for (final m in chain) ...m.boxTypeChoices.keys,
      ...?binder?.boxTypeChoices.keys,
    };
    final types = <String>{
      for (final id in [page.id, ...descendants]) ...typesOf(chainOf(id, after: false)),
      for (final id in [page.id, ...descendants]) ...typesOf(chainOf(id, after: true)),
    };
    Set<String> off(List<PageMeta> chain) => {
      for (final t in types)
        if (!effectiveBoxTypeAllowed(t, chain, binder: binder).allowed) t,
    };
    final moved = [page.id, ...descendants];
    if (stewardMoveLoosens(
      pages: moved,
      accessBefore: (id) => effectiveAiAccess(chainOf(id, after: false), binder: binder).value,
      accessAfter: (id) => effectiveAiAccess(chainOf(id, after: true), binder: binder).value,
      disallowedBefore: (id) => off(chainOf(id, after: false)),
      disallowedAfter: (id) => off(chainOf(id, after: true)),
    )) {
      return AiLinkError(AiLinkCode.notPermitted, 'That move would open pages to more access, so it was refused.');
    }
    final order = stewardNextOrder([
      for (final p in inBinder.values)
        if (p.page.meta.parentId == parentId && p.id != page.id) p.page.meta.order,
    ]);
    return _StewardPlan(
      path: page.path!,
      result: {'page': page.id},
      build: (bytes) {
        final text = _text(bytes);
        final parsed = text == null ? null : _parse(text);
        if (text == null || parsed == null || parsed.id != page.id) return _error(AiLinkCode.noBox);
        final out = spliceMetaFields(text, (m) => m.withPlacement(parentId: parentId, order: order));
        return out == null ? _error(AiLinkCode.saveFailed) : utf8.encode(out);
      },
    );
  }

  // A steward read (`steward_info`, `list_binder`, `read_inbox`) built from
  // the saved files for the checked code [c]: ids filtered to the reachable
  // set (N5), entries only the code's own (B9), never a hash or another code.
  AiLinkResponse _stewardRead(NotedLibrary library, _StewardChecked c, String op, Map<String, Object?> args) {
    final reach = [
      for (final p in library.pages)
        if (_reaches(library, p, c.binder)) p,
    ];
    final ids = {for (final p in reach) p.id};
    switch (op) {
      case 'list_binder':
        return AiLinkStewardDone({
          'pages': [
            for (final p in reach)
              {
                'id': p.id,
                'title': p.title,
                'parent': ids.contains(p.page.meta.parentId) ? p.page.meta.parentId : null,
                'order': p.page.meta.order,
              },
          ],
        });
      case 'read_inbox':
        final inbox = _inboxOf(library, c);
        if (inbox is AiLinkError) return inbox;
        final status = args['status'] is String ? args['status']! as String : null;
        return AiLinkStewardDone({
          'entries': [
            for (final e in (inbox as StewardInboxData).entriesFor(c.code.id, status: status))
              {
                ...e.json,
                if (e.filed != null && !ids.contains(e.filed!.page)) 'filed': '(not reachable)',
              },
          ],
        });
      default:
        final own = <Map<String, Object?>>[];
        for (final p in reach) {
          // Whether the page (its header, the chain above it and the binder) allows
          // a box type, by type: a box of a type it disallows is never decoded,
          // so not listed (what the app's listing calls `unchecked`: neither
          // owned nor orphaned; invariant 2, 0111, 0166).
          final allowedTypes = <String, bool>{};
          bool typeAllowed(String t) => allowedTypes[t] ??= _typeAllowed(library, p, t);
          for (final n in p.page.nodes) {
            // The types a steward writes (stewardWritableTypes), at the
            // versions it writes; their settings are the data's `settings`.
            // An AI box is listed only when this code owns it (a steward never
            // writes it; the id is what request_writer_code needs).
            final isAi = n is BoxRecord && n.typeId == aiBoxTypeId && n.dataVersion == aiWriteVersion;
            if (n is! BoxRecord || !(isStewardWritable(n.typeId, n.dataVersion) || isAi)) continue;
            if (!typeAllowed(n.typeId)) continue;
            final json = _boxJson(n, n.typeId, n.dataVersion);
            // A sealed box's levels grant nothing: it isn't listed.
            final s = json == null ? null : BoxSettings.read(grantingSettings(n, settingsOfData(json)));
            if (s == null || (isAi && !s.ownedBy(c.ref))) continue;
            final type = n.typeId == flowTypeId ? 'flow' : (isAi ? 'ai' : 'note');
            final level = stewardLevelFor(n.typeId, settingsOfData(json!), c.code.id, steward: c.ref);
            if (level == StewardLevel.read) continue;
            final confirmed = stewardLevelsFor(settingsOfData(json), c.code.id, c.confirmedAt(p.id, n.id), typeId: n.typeId, steward: c.ref).confirmed;
            own.add({
              'page': p.id,
              'box': n.id,
              'type': type,
              'level': level.wire,
              if (s.ownedBy(c.ref)) 'owned': true,
              if (!confirmed.covers(level)) 'confirmed': false,
              // The user allowed replacing text this steward didn't write.
              if (type == 'note' && s.replacesOthers(c.ref)) 'replace_others': true,
              // A box over its size limit: roll it over before the next write.
              if (rolloverDue(n)) 'rollover_due': true,
              // What the next write_box of the box may be conditioned on.
              'revision': boxContentRevision(json),
            });
          }
        }
        // The proposals for the boxes this steward reaches, by derived state
        // (the open ones, and those decided in the last 30 days), counted from
        // the binder file and its counting copies; none when there are none.
        final proposals = <String, int>{'open': 0, 'out of date': 0, 'applied': 0, 'rejected': 0};
        final clock = DateTime.now().millisecondsSinceEpoch;
        for (final p in reach) {
          if (p.location.proposals.isEmpty) continue;
          for (final n in p.page.nodes) {
            if (n is! BoxRecord || n.typeId != flowTypeId || n.dataVersion != flowDataVersion) continue;
            if (!_typeAllowed(library, p, n.typeId)) continue;
            final json = _boxJson(n, n.typeId, n.dataVersion);
            final FlowData flow;
            try {
              flow = FlowData.fromJson(json);
            } on FormatException {
              continue;
            }
            for (final v in trackerProposalViews(p.location.proposals, pageId: p.id, boxId: n.id, box: flow, now: clock)) {
              final word = v.state.status.word;
              if (proposals.containsKey(word)) proposals[word] = proposals[word]! + 1;
            }
          }
        }
        return AiLinkStewardDone({
          'label': c.code.label,
          'rules': noteToMarkdown(c.data.rules),
          'closedWrites': c.data.closedWrites,
          'stewardBox': c.stewardId,
          'inbox': c.inbox?.id,
          if (c.twoBoxes) 'problem': stewardTwoBoxesText,
          'boxes': own,
          if (proposals.values.any((n) => n > 0)) 'proposals': proposals,
        });
    }
  }

  // ---- rollover_box (task 8) -------------------------------------------------

  // The AI-facing refusal for [why] from [rolloverRefusal].
  AiLinkError _rolloverError(String why) {
    if (why == stewardAutoCommitUnconfirmed) return AiLinkError(AiLinkCode.notApproved, approveInNotedFirst);
    if (why.startsWith('Rolling over this box needs')) return AiLinkError(AiLinkCode.notPermitted, why);
    if (why == 'A reason is required.' || why.startsWith('The reason is longer')) return AiLinkError(AiLinkCode.badRequest, why);
    return AiLinkError(AiLinkCode.notWritable, why);
  }

  // The plan of a rollover of box `box_id` on [page] into `archive_page`, from
  // the library as loaded; every check runs again on the bytes in
  // [_rolloverHeld].
  Object _rolloverPlan(
    NotedLibrary library,
    _StewardChecked c,
    LibraryPage page,
    Map<String, Object?> args,
    LibraryPage? Function(String? id) reachable, {
    String? device,
  }) {
    String? str(String k) => args[k] is String ? args[k]! as String : null;
    final boxId = str('box_id');
    if (boxId == null) return AiLinkError(AiLinkCode.badRequest, 'The tool needs box_id.');
    final reason = (str('reason') ?? '').trim();
    final archiveId = str('archive_page');
    if (archiveId == null || archiveId.isEmpty) return AiLinkError(AiLinkCode.badRequest, rolloverNoArchiveText);
    final archive = reachable(archiveId);
    if (archive == null || archive.path == null) return AiLinkError(AiLinkCode.noBox, stewardNotReachableText);
    if (archive.id == page.id) {
      return AiLinkError(AiLinkCode.badRequest, "The archive page can't be the page of the box.");
    }
    final box = page.page.node(boxId);
    if (box is! BoxRecord) return _error(AiLinkCode.noBox);
    // Availability of the box type on the live page first, before anything of the
    // box is decoded (0111, 0166).
    if (!_typeAllowed(library, page, box.typeId)) return _error(AiLinkCode.notWritable);
    final why = rolloverRefusal(box, c.code.id, confirmedHere: c.confirmedAt(page.id, boxId), reason: reason, steward: c.ref);
    if (why != null) return _rolloverError(why);
    if (archiveCopyRefusal(archive.page) case final why?) return AiLinkError(AiLinkCode.notWritable, why);
    if (!_typeAllowed(library, archive, box.typeId)) {
      return AiLinkError(AiLinkCode.notWritable, 'The archive page does not allow this kind of box.');
    }
    return _StewardPlan(
      path: page.path!,
      result: {'page': page.id, 'box': boxId, 'archive_page': archive.id},
      build: (_) => _error(AiLinkCode.saveFailed),
      rollover: RolloverPlan(
        library: library,
        live: page,
        archive: archive,
        boxId: boxId,
        reason: reason,
        rolloverId: _newRev(),
        copyId: _newRev(),
      ),
    );
  }

  // Reads the page file [path] as the running lock's identity reads it: the
  // bytes, the text and the page, or null.
  Future<({List<int> bytes, String text, NotedPage page})?> _readPageFile(String path) async {
    try {
      final bytes = await NotedLibrary.readSource(await LockIdentity.of(dataDir), path);
      if (bytes == null) return null;
      final text = _text(bytes);
      final page = text == null ? null : _parse(text);
      return page == null ? null : (bytes: bytes, text: text!, page: page);
    } on Object {
      return null;
    }
  }

  // The archive page as [bytes] hold it: still reached by this binder's steward
  // with the chain as it is now, and still allowing the box's type.
  Future<AiLinkError?> _rolloverArchiveCheck(_StewardChecked c, RolloverPlan r, List<int> bytes, String typeId) async {
    final library = r.library = await NotedLibrary.load(dataDir);
    final text = _text(bytes);
    final parsed = text == null ? null : _parse(text);
    final entry = parsed == null ? null : _inBinder(library, parsed.id, c.binder);
    if (parsed == null || entry == null || parsed.id != r.archive.id) return _error(AiLinkCode.noBox);
    if (_reachRefusal(library, entry, parsed.meta) case final why?) return why;
    if (!_typeAllowed(library, entry, typeId, header: parsed.meta) || !r.allowedOnDisk(parsed.meta, typeId)) {
      return AiLinkError(AiLinkCode.notWritable, 'The archive page does not allow this kind of box.');
    }
    if (archiveCopyRefusal(parsed) case final why?) return AiLinkError(AiLinkCode.notWritable, why);
    return null;
  }

  // The live box's type as the live page [bytes] and the chain above it allow it
  // now (the header and the ancestors are read again, 0111, 0166).
  Future<AiLinkError?> _rolloverLiveTypeCheck(_StewardChecked c, RolloverPlan r, List<int> bytes, String typeId) async {
    final library = r.library = await NotedLibrary.load(dataDir);
    final text = _text(bytes);
    final parsed = text == null ? null : _parse(text);
    final entry = parsed == null ? null : _inBinder(library, parsed.id, c.binder);
    if (parsed == null || entry == null || parsed.id != r.live.id) return _error(AiLinkCode.noBox);
    if (!_typeAllowed(library, entry, typeId, header: parsed.meta) || !r.allowedOnDisk(parsed.meta, typeId)) return _error(AiLinkCode.notWritable);
    return null;
  }

  // The rollover, under one hold of the running lock: copy to the archive page,
  // verify it from a fresh read, then clear the verified blocks from the live
  // box, retrying the clear on a changed file (never the copy). The old live
  // bytes are retired only while the archive file still holds the copy.
  // Null: look again (only before the copy was published).
  Future<Object?> _rolloverHeld({
    required String token,
    required String op,
    required Map<String, Object?> args,
    required NotedLibrary library,
    required _StewardChecked checked,
    required _StewardPlan plan,
    required int attempt,
    required bool Function() alive,
    required bool Function(String folder) granted,
    required bool Function(String folder) mayCommit,
    required void Function() abandonCommit,
    required AiLinkError Function(AiLinkCode code) failed,
    required void Function() onCopy,
  }) async {
    final r = plan.rollover!;
    final device = computerName();
    final code = checked.code.id;
    final writer = ClosedWriter(dataDir: dataDir, folders: library.folders)..isGranted = granted;
    final archivePath = r.archive.path!;
    final livePath = plan.path;
    var archiveWritten = false;
    if (beforeRead != null) await beforeRead!(attempt);
    final live0 = await _readPageFile(livePath);
    final arch0 = await _readPageFile(archivePath);
    if (live0 == null || arch0 == null || live0.page.id != r.live.id || arch0.page.id != r.archive.id) {
      return _error(AiLinkCode.noBox);
    }
    final box0 = live0.page.node(r.boxId);
    if (box0 is! BoxRecord) return _error(AiLinkCode.noBox);
    if (!_typeAllowed(library, r.live, box0.typeId, header: live0.page.meta)) {
      return _error(AiLinkCode.notWritable);
    }
    AiLinkError? refusal(BoxRecord b) {
      final why = rolloverRefusal(b, code, confirmedHere: checked.confirmedAt(r.live.id, r.boxId), reason: r.reason, steward: checked.ref);
      return why == null ? null : _rolloverError(why);
    }

    final first = refusal(box0);
    if (first != null) return first;
    final archiveCheck = await _rolloverArchiveCheck(checked, r, arch0.bytes, box0.typeId);
    if (archiveCheck != null) return archiveCheck;
    final liveBlocks = rolloverBlocksOf(box0.data)!;
    final lastId = RolloverSettings.ofBox(box0).lastId;

    // ---- copy (or resume an unfinished copy of this box) ----
    final unfinished = unfinishedArchiveCopy(arch0.page, sourceBox: r.boxId, typeId: box0.typeId, after: lastId, live: liveBlocks);
    final String copyId;
    final String rolloverId;
    final List<Object?> blocks;
    final int to;
    if (unfinished != null) {
      copyId = unfinished.id;
      rolloverId = unfinished.seal!.rollover!;
      blocks = rolloverBlocksOf(unfinished.data)!;
      to = unfinished.seal!.to ?? _clock().millisecondsSinceEpoch;
    } else {
      to = _clock().millisecondsSinceEpoch;
      // On a managed archive page the copy is placed by the layout, before it
      // is sealed (a sealed box takes no layout command).
      final placed = arch0.page.meta.isManaged
          ? placeManagedNew(
              arch0.page,
              area: box0.layout?.area ?? LayoutArea.main,
              height: box0.bounds.height,
              // Unmeasured here: the live box was measured at another width, or never.
              estimated: (box0.layout?.area ?? LayoutArea.main).width != box0.bounds.width || (box0.layout?.estimated ?? false),
            )
          : null;
      final built = buildArchiveCopy(
        live: box0,
        newBoxId: r.copyId,
        bounds: placed?.bounds ?? _newBoxBounds(arch0.page, width: box0.bounds.width, height: box0.bounds.height),
        layout: placed?.layout.toRaw(),
        rolloverId: r.rolloverId,
        after: lastId,
        from: RolloverSettings.ofBox(box0).lastAt,
        to: to,
        reason: r.reason,
        sourcePage: r.live.id,
        sourceTitle: r.live.title,
        rev: _newRev(),
        device: device,
      );
      final out = built == null ? null : spliceAppendNode(arch0.text, built.box);
      if (built == null || out == null) return _error(AiLinkCode.saveFailed);
      copyId = built.box.id;
      rolloverId = r.rolloverId;
      blocks = built.blocks;
      final watch = StewardWatch(dataDir, r.library, checked.binder, folder: r.live.location.path, op: op, args: args, target: archivePath);
      final lastCopy = await _rolloverLastCheck(token, op, args, plan, null, checked, r, arch0.bytes, box0.typeId);
      if (lastCopy != null) return lastCopy;
      if (rolloverSeam != null) await rolloverSeam!('archive-writer', writer);
      var open = false; // the archive page may have changed
      bool may([File? aside]) => watch.stands(r.library, aside: aside?.path) && mayCommit(File(archivePath).parent.path);
      final copied = await writer.replacePage(
        archivePath,
        expected: arch0.bytes,
        text: utf8.encode(out),
        alive: alive,
        mayCommit: () => open = may(),
        mayPublish: may,
        abandonCommit: () {
          open = false;
          abandonCommit();
        },
      );
      if (watch.changed && !open) return attempt == 0 ? null : _error(AiLinkCode.busy);
      switch (copied) {
        case PageReplace.done:
          // A file has changed: from here the time limit no longer applies
          // (0144), whatever happens to the live page's move aside.
          archiveWritten = true;
          break;
        case PageReplace.changed:
          return attempt == 0 ? null : _error(AiLinkCode.busy);
        // The archive copy may be there: nothing more is moved (R-7).
        case PageReplace.busy || PageReplace.unconfirmed:
          return failed(AiLinkCode.busy);
        case PageReplace.refused:
          return failed(AiLinkCode.saveFailed);
      }
    }
    onCopy(); // every refusal from here says a copy may be there ([ClosedWriteResult.copyMade])
    bool above(PageMeta m) => r.allowedOnDisk(m, box0.typeId);
    bool archiveHoldsNow() =>
        ClosedWriter.archiveHoldsFileSync(archivePath, pageId: r.archive.id, boxId: copyId, typeId: box0.typeId, blocks: blocks, rollover: rolloverId, allowedAbove: above);
    if (rolloverSeam != null) await rolloverSeam!('copied', writer);

    // ---- verify, from a fresh read of the archive file ----
    final unverified = AiLinkError(AiLinkCode.busy, aiRolloverUnverifiedText);
    final arch1 = await _readPageFile(archivePath);
    if (arch1 == null || arch1.page.id != r.archive.id) return unverified;
    if (await _rolloverArchiveCheck(checked, r, arch1.bytes, box0.typeId) case final off?) return off; // before the copy is decoded
    if (!archiveHolds(arch1.page, boxId: copyId, typeId: box0.typeId, blocks: blocks, rollover: rolloverId, allowedAbove: above)) return unverified;
    if (rolloverSeam != null) await rolloverSeam!('verified', writer);

    // ---- clear: re-read, check again, publish; retried on a changed file ----
    for (var tries = 0; tries < 3; tries++) {
      if (rolloverSeam != null) await rolloverSeam!('beforeClear', writer);
      if (!alive()) return _error(AiLinkCode.busy);
      final live = await _readPageFile(livePath);
      if (live == null || live.page.id != r.live.id) return _error(AiLinkCode.noBox);
      final box = live.page.node(r.boxId);
      if (box is! BoxRecord) return _error(AiLinkCode.noBox);
      final typeOff = await _rolloverLiveTypeCheck(checked, r, live.bytes, box.typeId);
      if (typeOff != null) return typeOff;
      final again = refusal(box);
      if (again != null) return again;
      final cleared = clearRolledBlocks(
        box,
        blocks,
        rolloverId: rolloverId,
        after: lastId,
        at: to,
        mode: effectiveRolloverMode(box.typeId, rolloverBoxSettings(box)),
        newRev: _newRev(),
        device: device,
      );
      if (cleared.box == null) return AiLinkError(AiLinkCode.busy, cleared.why);
      final next = cleared.box!;
      final String? out;
      try {
        out = spliceBoxContent(
          live.text,
          r.boxId,
          data: next.data!,
          dataVersion: next.dataVersion,
          snapshotText: next.snapshotText,
          newRev: next.rev!,
          device: device,
          at: to,
        );
      } on SealedBoxError catch (e) {
        return AiLinkError(AiLinkCode.notWritable, e.message);
      }
      if (out == null) return _error(AiLinkCode.saveFailed);
      final watch = StewardWatch(dataDir, r.library, checked.binder, folder: r.live.location.path, op: op, args: args, target: livePath);
      final last = await _rolloverLastCheck(token, op, args, plan, live.bytes, checked, r, null, box.typeId);
      if (last != null) return last;
      // The archive file, what is above both pages and the steward's files, read once more right before the live file moves, and
      // the archive's again right before the old bytes are retired.
      final w = ClosedWriter(dataDir: dataDir, folders: library.folders)..isGranted = granted;
      if (rolloverSeam != null) await rolloverSeam!('live-writer', w);
      var held = true; // the archive held the copy when last asked
      var clearing = false; // the live page may have changed
      bool may([File? aside]) => (held = archiveHoldsNow()) && r.allowedOnDisk(live.page.meta, box.typeId) && watch.stands(r.library, aside: aside?.path) && mayCommit(File(livePath).parent.path);
      final res = await w.replacePage(
        livePath,
        expected: live.bytes,
        text: utf8.encode(out),
        alive: alive,
        mayCommit: () => clearing = may(),
        // The live page may be above the archive page: read where it is now.
        mayPublish: (aside) => whileMoved(r, livePath, aside, () => may(aside)),
        abandonCommit: () {
          clearing = false;
          if (!archiveWritten) abandonCommit();
        },
        stillRedundant: archiveHoldsNow,
      );
      switch (res) {
        case PageReplace.done:
          return AiLinkStewardDone({...plan.result, 'archive_box': copyId, 'rollover': rolloverId});
        case PageReplace.changed:
          // Nothing of this rollover has changed a file yet when it goes on
          // from an earlier copy: the time limit applies again before the next
          // try (0144).
          if (!archiveWritten) abandonCommit();
          continue;
        case PageReplace.busy || PageReplace.unconfirmed || PageReplace.refused:
          if (clearing) return AiLinkError(AiLinkCode.busy, aiPublicationUnsureText);
          if (!held) return unverified;
          if (watch.changed) continue; // the page is as it was: every check again, on the files as they are
          return _error(res == PageReplace.refused ? AiLinkCode.saveFailed : AiLinkCode.busy);
      }
    }
    return AiLinkError(AiLinkCode.busy, 'The page keeps changing. Try again.');
  }

  // The last check before a rollover publish: the code, its approval and the
  // steward box again, reach on the live bytes ([liveBytes]) or on the archive
  // bytes ([archiveBytes]).
  Future<AiLinkError?> _rolloverLastCheck(
    String token,
    String op,
    Map<String, Object?> args,
    _StewardPlan plan,
    List<int>? liveBytes,
    _StewardChecked checked,
    RolloverPlan r,
    List<int>? archiveBytes,
    String typeId,
  ) async {
    final live = await _stewardLastCheck(token, op, args, plan, liveBytes);
    if (live != null) return live as AiLinkError;
    if (liveBytes != null) {
      final typeOff = await _rolloverLiveTypeCheck(checked, r, liveBytes, typeId);
      if (typeOff != null) return typeOff;
    }
    if (archiveBytes != null) return _rolloverArchiveCheck(checked, r, archiveBytes, typeId);
    // The live publish: the archive as the file holds it now.
    final arch = await _readPageFile(r.archive.path!);
    if (arch == null) return _error(AiLinkCode.noBox);
    return _rolloverArchiveCheck(checked, r, arch.bytes, typeId);
  }
}

class _Chain {
  _Chain(this.metas, this.pages, this.endId);

  final List<PageMeta> metas;
  final List<LibraryPage> pages;

  /// The id of the missing page the chain ended at, if it did.
  final String? endId;
}

class _Refusal {
  _Refusal(this.code, this.page, [this.message, this.result]);

  final AiLinkCode code;
  final LibraryPage page;
  final String? message;

  /// The log's result when it isn't [code]'s wire name (`pending_approval`).
  final String? result;
}

// A refusal of a write: the code, the message for the AI and the log result.
class _Deny {
  const _Deny(this.code, [this.message, this.result]);

  final AiLinkCode code;
  final String? message;
  final String? result;
}

/// What a saved code is good for ([ClosedAccess.probe]).
final class ProbedCode {
  const ProbedCode._({this.page, this.binderId, this.organizes = false, this.readsPages = false, this.writesBox, this.permission});

  /// The page it is for, or the page of its box; null for a binder's code.
  final LibraryPage? page;

  /// The binder it is for, when it is a binder's.
  final String? binderId;

  /// An Organize code.
  final bool organizes;

  /// A page or binder code that reads.
  final bool readsPages;

  /// The box it writes, and what it may do there.
  final String? writesBox;
  final AiWriterPermission? permission;
}

// What [ClosedAccess._check] found: the code and the store, or an error.
class _Checked {
  const _Checked({this.code, this.view, this.hit, this.error});

  final AiCode? code;
  final AiAccessView? view;

  /// Where a code that lives in the document was found.
  final DocCodeHit? hit;
  final AiLinkError? error;
}

class _Written {
  const _Written(this.due, [this.revision, this.duplicate = false]);

  /// The entry had landed before: nothing was written now.
  final bool duplicate;

  /// The box's content revision as written, when it has one.
  final String? revision;

  /// The box is over its Size-limit rollover limit now (task 8).
  final bool due;
}

// What [ClosedAccess._stewardCheck] found for an Organize code.
class _StewardChecked {
  const _StewardChecked({
    required this.code,
    required this.ai,
    required this.approval,
    required this.location,
    required this.stewardId,
    required this.data,
    required this.binder,
    required this.inboxPage,
    required this.inbox,
    required this.twoBoxes,
    required this.view,
  });

  final StewardCode code;
  final AiCode ai;
  final StewardApproval approval;
  /// The binder folder the steward organizes.
  final LibraryLocation location;
  /// The id its codes are bound to: the steward box, or the binder file's
  /// `steward.id`.
  final String stewardId;
  final StewardBoxData data;
  final String binder;
  final LibraryPage? inboxPage;
  final BoxRecord? inbox;

  /// The binder has two steward boxes or two inboxes (only steward_info answers).
  final bool twoBoxes;
  final AiAccessView view;

  /// The steward the code belongs to: its id and the codes it holds (task 4b).
  /// Ownership and levels are the steward's, never the code's.
  StewardRef get ref => stewardRefOf(data, stewardId: stewardId, binderId: binder);

  /// The level of box [box] on page [page] confirmed on this machine for the
  /// steward (its entry, else the lowest of its codes' rows).
  StewardLevel confirmedAt(String page, String box) => view.confirmedStewardLevel(ref, binderId: binder, page: page, box: box);
}

// What a steward write publishes, and its answer then.
typedef _Built = ({List<int> bytes, Map<String, Object?> result});

// A steward write's target file and how its new bytes are built.
class _StewardPlan {
  _StewardPlan({
    required this.path,
    required this.result,
    required this.build,
    this.folder = '',
    this.create = false,
    this.newId,
    this.checkReach = true,
    this.rollover,
  });

  /// Set for `rollover_box`: the two-file operation ([ClosedAccess._rolloverHeld]).
  final RolloverPlan? rollover;

  /// Whether the target page must still be reached on the bytes about to be
  /// published (false for the inbox, reached through the code whatever its
  /// page's access).
  final bool checkReach;

  final String path;
  final String folder;
  final bool create;

  /// The id a new page, box or entry gets, kept for the re-check under the hold.
  final String? newId;
  final Map<String, Object?> result;

  /// The library its last check loaded.
  late NotedLibrary library;

  /// The new bytes from the bytes read under the hold, or an [AiLinkError].
  final Object Function(List<int> bytes) build;
}
