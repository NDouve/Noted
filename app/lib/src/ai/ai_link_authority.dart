// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:math' show Random;

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/widgets.dart' show StringCharacters;
import 'package:noted_core/noted_core.dart';

import 'ai_access_service.dart';
import 'ai_grants_basis.dart';
import 'ai_merge_service.dart';
import 'approval_attention.dart';

/// What the user is asked to allow.
class AiApprovalRequest {
  const AiApprovalRequest({
    required this.app,
    required this.write,
    required this.label,
    required this.perWrite,
    required this.expired,
    this.preview,
    this.closedApp = false,
    this.reach,
    this.reachName,
    this.settingsChanged = false,
    this.stewardBinder,
    this.autoCommitName,
    this.autoCommitLevel = StewardLevel.write,
    this.replaceOthers = false,
    this.writerCodes,
  });

  /// For a steward's request for Writer codes: one row per box, each with
  /// fields the steward can't shape ([AiWriterCodeRow]). The question names
  /// [stewardBinder] and [app]; the rows are shown apart from the sentence.
  final List<AiWriterCodeRow>? writerCodes;

  /// For an auto-commit set on another computer (B8): the note box's first
  /// line. The question reads: LABEL may add to and update (Write; Organize:
  /// add to, update, restructure, move and resize) "NAME", set on another
  /// computer. Allow here?
  final String? autoCommitName;

  /// The level being confirmed; the question describes its scope.
  final StewardLevel autoCommitLevel;

  /// With [autoCommitName]: the right asked about is to replace text the user
  /// wrote, not the level.
  final bool replaceOthers;

  /// For an Organize code: the title of the binder its steward would organize
  /// (0239). The question reads: An app that says it is "NAME" wants to
  /// organize the binder "TITLE". Allow?
  final String? stewardBinder;

  /// True when the code is approved here but its box's Writer settings were
  /// loosened on another computer since (0239, B8): the question asks about
  /// the new settings.
  final bool settingsChanged;

  /// What kind of thing the code reaches, as a phrase (`the AI box`, `the page
  /// and its subpages`, `the binder`); null when it can't be named, and the
  /// question then names only the code's label.
  final String? reach;

  /// The box's first line or the page's or binder's title, cleaned and cut
  /// short. Shown apart from the sentence, on its own line; null or empty: none.
  final String? reachName;

  /// The MCP client's name.
  final String app;

  /// Whether the code may write (a Writer code); else it only reads.
  final bool write;

  /// The code's label.
  final String label;

  /// True for "ask before each write" (a single write, with a [preview]);
  /// false for the one-time approval of a code.
  final bool perWrite;

  /// True when the request was made while Noted was closed and is asked about
  /// now, at startup.
  final bool closedApp;

  /// A short look at what would be written.
  final String? preview;

  /// Completes when the request no longer waits (timed out): a dialog should
  /// close itself.
  final Future<void> expired;

  /// The question: "APP wants to read|read and write LABEL. Allow?" (the verb
  /// follows the code's role), or for a single write "APP wants to write to
  /// LABEL. Allow?". With a [reach] it names what is reached and the code:
  /// `APP wants to read the AI box (code "Research reader"). Allow?`; the name
  /// ([reachName]) is shown beneath.
  /// A question about a request made while Noted was closed says so.
  ///
  /// The client's name is only what it says (nothing checks it): a request
  /// that carried one reads `An app that says it is "NAME" wants to ...`; one
  /// without reads `An AI app wants to ...`.
  String get message {
    if (writerCodes != null) {
      final who = app == _unnamedApp ? 'an app that gave no name' : 'app "$app", as it says';
      return 'The steward of ${stewardBinder ?? 'this binder'} ($who) asks for Writer codes for ${writerCodes!.length == 1 ? 'one box' : '${writerCodes!.length} boxes'}. Noted saves each code on this computer under the name shown; the steward never sees a code, and any AI app on this computer that uses Noted\'s server can use the name to '
          'write to these boxes.';
    }
    final box = autoCommitName;
    if (box != null) {
      final scope = autoCommitLevel == StewardLevel.organize ? 'add to, update, restructure, move and resize' : 'add to and update';
      final where = box.isEmpty ? 'a box that is empty now' : '"$box"';
      final what = replaceOthers
          ? '$label may replace text you wrote in $where, set on another computer. The old text is kept for 30 days, under Previous versions in the box\'s menu.'
          : '$label may $scope "$box", set on another computer.';
      return closedApp ? '$what It asked while Noted was closed. Allow here?' : '$what Allow here?';
    }
    final binder = stewardBinder;
    if (binder != null) {
      final who = app == _unnamedApp ? app : 'An app that says it is "$app"';
      return '$who wants to organize the binder "$binder". Allow?';
    }
    if (settingsChanged) {
      final what = "$label's settings were changed on another computer.";
      return closedApp ? '$what It asked while Noted was closed. Allow?' : '$what Allow?';
    }
    final who = app == _unnamedApp ? app : 'An app that says it is "$app"';
    final r = reach;
    if (perWrite) {
      return r == null ? '$who wants to write to $label. Allow?' : '$who wants to write to $r (code "$label"). Allow?';
    }
    final verb = write ? 'read and write' : 'read';
    final what = r == null ? '$who wants to $verb $label.' : '$who wants to $verb $r (code "$label").';
    return closedApp ? '$what It asked while Noted was closed. Allow?' : '$what Allow?';
  }
}

/// What a request for Writer codes without an alias is refused with: the AI
/// server is older than this Noted, so nothing is issued and no code is answered.
const String stewardCodesAliasMissingText =
    'Each box needs an "alias": the name Noted saves its code under on this computer. If one was given and still missing here, the AI server is older than Noted: update it.';

/// What a request for an alias is refused with when another code holds the name.
const String stewardCodesAliasTakenText = 'That alias is already saved for another code. Choose another name.';

/// Where a box's alias stands in a request for Writer codes (0272).
enum AiAliasProgress { pending, saved, revoked, leftOver }

/// One box of a steward's request for Writer codes, as the question shows it.
/// Every field is its own line in the dialog (never inside a sentence), and
/// the strings are cleaned like an app name and cut to 80 characters.
class AiWriterCodeRow {
  const AiWriterCodeRow({
    required this.box,
    required this.page,
    required this.label,
    required this.permission,
    required this.closedWrites,
    required this.replacesWriter,
    required this.alias,
  });

  /// The box's first line, or `empty`.
  final String box;

  /// The page's title.
  final String page;

  /// What the code is for, as the steward named it.
  final String label;

  /// What the code may do: a chip from the enum, not the steward's words.
  final AiWriterPermission permission;

  /// Whether the code may write while Noted is closed.
  final bool closedWrites;

  /// Whether the box has a live Writer code that this one retires.
  final bool replacesWriter;

  /// The name the code is saved under on this computer (0272); the AI receives
  /// this name, never the code.
  final String alias;

  /// The permission as the dialog says it.
  String get permissionText => switch (permission) {
    AiWriterPermission.append => 'Append only',
    AiWriterPermission.edit => 'Edit',
    AiWriterPermission.full => 'Full replace',
  };
}

/// One box a request_writer_code asks a Writer code for, as the steward gave it
/// (the label already cleaned).
class AiWriterCodeAsk {
  const AiWriterCodeAsk({
    required this.page,
    required this.box,
    required this.label,
    required this.permission,
    required this.closedWrites,
    required this.alias,
  });

  final String page;
  final String box;
  final String label;
  final AiWriterPermission permission;
  final bool closedWrites;

  /// The alias to save the code under, as the steward named it (cleaned).
  final String alias;
}

/// A box that passed the checks of a request_writer_code: what the question
/// shows, and the state the checks saw (R-2). The commit compares that state
/// again on the file's bytes, so a box that changed while the user was asked is
/// refused. It also holds what the box's job has recorded, which the answer is
/// read from (revision 3.2: nothing is committed in memory before the page file
/// is published).
class AiWriterCodePlan {
  AiWriterCodePlan({
    required this.ask,
    required this.pageTitle,
    required this.boxName,
    required this.written,
    required this.writerIds,
    required this.access,
  });

  final AiWriterCodeAsk ask;
  final String pageTitle;

  /// The box's first line, raw ('' for an empty box).
  final String boxName;

  /// The box record's written form when checked (content, rev and settings
  /// together, so a change with an equal rev and different content differs),
  /// its live Writer ids (the document's and an older build's) and its `access`
  /// settings (canonical JSON).
  final String written;
  final List<String> writerIds;
  final String access;

  /// True once the request's cutoff passed: every later last check answers
  /// `busy`. Set by the authority.
  bool Function() abandoned = _notAbandoned;

  /// The box's issuing mark (the notebook's), taken before its job.
  Object? mark;

  /// The code the last check before the OS publish said yes to: its text and
  /// id, the older build's Writers it tombstoned and the settings it was
  /// granted under. A later no clears it; the answer carries the code while it
  /// is set.
  String? recordedToken;
  String? recordedId;
  List<String> recordedLegacy = const [];
  AiGrantedUnder? recordedUnder;

  /// The code of the try now in the change callback, which the next yes
  /// records (each try makes its own).
  String? pendingToken;
  String? pendingId;
  List<String> pendingLegacy = const [];
  List<String> pendingDocument = const [];
  AiGrantedUnder? pendingUnder;

  /// The box record as the file held it in this try, its older build's Writers
  /// in the store, for the last check to compare.
  String? fileBox;

  /// A stored Organize that was loosened on another computer and not confirmed
  /// here (B8): the user is asked before the issue question, and [confirmHere]
  /// records the answer. Set by the notebook's check.
  bool needsConfirm = false;
  void Function()? confirmHere;

  /// The box's own refusal (before any yes): the answer says so.
  AiLinkError? refusal;

  /// The new code entry is known to be in the page file (the housekeeping and
  /// the activity line ran).
  bool inFile = false;

  /// The code id the alias held when the question was prepared: the id of this
  /// box's Writer, or a revoked code's. The save compares with it under the
  /// lock. Null: the name was free.
  String? aliasSeenId;

  /// How the alias of the new code ended (0272): saved; saved nowhere, so the
  /// code was revoked; or saved nowhere and the revoke did not land either.
  AiAliasProgress aliasProgress = AiAliasProgress.pending;

  /// Told once when the box is known to be in the page file.
  void Function()? onInFile;
  String? inFileId;

  /// Records the pending code as the one the last check said yes to.
  void recordYes() {
    recordedToken = pendingToken;
    recordedId = pendingId;
    recordedLegacy = pendingLegacy;
    recordedUnder = pendingUnder;
  }

  /// A later no: the record is cleared.
  void clearRecord() {
    recordedToken = null;
    recordedId = null;
    recordedLegacy = const [];
    recordedUnder = null;
  }

  /// Records that the new entry is in the page file, once; runs [onInFile].
  void confirmInFile(String id) {
    if (inFile) return;
    inFile = true;
    inFileId = id;
    try {
      onInFile?.call();
    } on Object {
      // The activity line is a convenience.
    }
  }
}

bool _notAbandoned() => false;

/// Thrown by a code lookup that finds its code on a box the app is issuing a
/// Writer code for: the request answers `busy` (revision 3.2), with [message]
/// when there is more to say.
class AiLookupBusy implements Exception {
  const AiLookupBusy([this.message]);

  final String? message;
}

/// What the host found for a request_writer_code: the first refusal (naming
/// the index of the box), or a plan for every box.
typedef AiWriterCodeCheck = ({AiLinkError? error, int index, List<AiWriterCodePlan> plans});

// What [cleanAiAppName] gives for a request with no name.
final String _unnamedApp = cleanAiAppName(null);

/// Asks the user; true if they allowed it.
typedef AiApprover = Future<bool> Function(AiApprovalRequest request);

/// The time limits of the link, replaceable in tests.
class AiLinkTimings {
  const AiLinkTimings({
    this.approval = aiLinkApprovalTimeout,
    this.deadline = const Duration(seconds: 50),
    this.denyCooldown = const Duration(seconds: 30),
    this.reachLookup = const Duration(seconds: 2),
  });

  /// The least time a per-write question needs: naming what is reached, then
  /// five seconds to answer. With less left the write answers `busy` before any
  /// question is shown.
  Duration get minQuestion => reachLookup + const Duration(seconds: 5);

  /// The most time naming what a code reaches may take before a question is
  /// asked; past it the question names only the code.
  final Duration reachLookup;

  /// How long one question may stay open.
  final Duration approval;

  /// The whole time a request may take, shared by the approval question, the
  /// wait for the notebook to load and the per-write question. It is below
  /// the MCP client's 55 s, so the app answers before the client gives up.
  final Duration deadline;

  /// After the user denies a code, further requests of that code are refused
  /// without a question for this long.
  final Duration denyCooldown;
}

/// How many questions may wait at once, over all codes (one on screen, the
/// rest queued); more get `busy`, so questions can't use up the link's eight
/// connections.
const int aiMaxPendingPrompts = 4;

/// How many questions one code may have waiting at once, so a code can't keep
/// the other codes' questions out.
const int aiMaxPendingPromptsPerCode = 1;

/// What the authority needs from the notebook.
abstract interface class AiLinkHost {
  /// Waits up to [timeout] for the notebook to finish loading; false if it
  /// didn't.
  Future<bool> aiWaitLoaded(Duration timeout);

  /// The page that holds box [boxId], looking at [hint] first; null if none.
  /// The page's AI access is not looked at: a box is reached by its own code.
  Future<String?> aiPageOfBox(String boxId, {String? hint}); // may throw [AiLookupBusy]

  /// What [target] is called on screen, for the question put to the user: a
  /// page's or binder's title, or the first line of a box's saved text (empty
  /// for an empty box). Null if it can't be found. Never more than the user
  /// already sees.
  Future<String?> aiTargetName(AiCodeTarget target);

  /// The folder page [pageId] is saved in; empty for one saved in none that
  /// was chosen, null if it isn't listed.
  String? aiFolderOf(String pageId);

  /// The ids of the pages the code target covers that an AI with the code may
  /// read: Open or Privileged by effective access, never Guarded, never a page
  /// of a locked binder.
  List<String> aiReadablePages(AiCodeTarget target);

  /// Where the code [codeId] grants when it lives in an AI box's settings
  /// (0239): the record, on its own page, whose settings list it (B5), with
  /// the tombstones of that box and its conflict versions. Null if no such
  /// record is found (a copy grants nothing). Looks at the open page as it is
  /// now, else at saved pages. With [persisted], the saved pages only, the open
  /// one read from its file, never the screen (a write that names a revision is
  /// judged on the saved file, so its Ask is read there too).
  Future<DocCodeHit?> aiFindCode(String codeId, {bool persisted = false});

  /// Why the box's record refuses [code], an older build's code for a box, as
  /// it is now (the record governs; a legacy row can only be more
  /// restrictive): its settings list the code's id under `revoked`, listed
  /// there or not, or list it with another key, or expired. The page is the one
  /// the code's target names; a target that names none is checked on every
  /// readable page holding a box with that id. Null (no objection) only when
  /// the box's settings were read and hold none of that: a page that can't be
  /// read is `busy`, a type the page disallows, a box that can't be decoded or
  /// settings of an unknown version are `not_writable`, a named page that is
  /// not listed `no_box`, and a box being issued a code for `busy`.
  Future<AiLinkCode?> aiLegacyCodeRefusal(AiCode code);

  /// Whether a write of [code], an older build's code, to box [boxId] asks
  /// first: the machine's store says so, or the box's settings list [code] bound
  /// and ask. The box is looked for as [aiWriteBox] looks for it, on the page
  /// that holds it now. True when that page can't be read; false when no page
  /// holds the box. With [persisted], the open page is read from its file,
  /// never the screen.
  Future<bool> aiLegacyCodeAsks(AiCode code, String boxId, {bool persisted = false});

  /// The binder steward box whose codes list the Organize code [codeId],
  /// bound to that box and binder (B5), with its page and binder title; null
  /// if none (0239).
  Future<StewardHit?> aiFindStewardCode(String codeId);

  /// Why the steward of [hit] may do nothing now, for every tool, reads
  /// included (N7): its steward box is conflicted, its binder holds two steward
  /// or inbox boxes, the steward types are disallowed there, or the binder is
  /// locked. Null: valid.
  Future<AiLinkCode?> aiStewardValidity(StewardHit hit);

  /// Carries out the steward write [op] with [args] for the code of [hit]
  /// through the app's own save path, checking the code again right before
  /// each change with [recheck] (null: still valid), and that every folder it
  /// goes to is the one [request] names. Returns what changed, or a refusal.
  Future<AiLinkResponse> aiStewardWrite(
    String op,
    Map<String, Object?> args,
    StewardHit hit, {
    required AiLinkCode? Function() recheck,
    Future<AiConfirmAnswer> Function(String boxName, StewardLevel level, {String? replaceIn})? confirmAutoCommit,
    AiWriterCodePlan? writerCode,
    AiLinkRequest? request,
  });

  /// Checks the boxes of a request_writer_code for the Organize code of [hit],
  /// before any question is asked: each must be an AI box on a page the code
  /// reaches that the code may organize (confirmed here), unconflicted, of an
  /// allowed type, with settings of a known version, and not asking before each
  /// write when closed writes are asked for. The first box that fails refuses
  /// the whole request (its index). Reads only.
  Future<AiWriterCodeCheck> aiCheckWriterCodes(StewardHit hit, List<AiWriterCodeAsk> asks);

  /// The boxes whose steward level for the steward of [hit] is above what
  /// this machine confirmed (loosened on another computer), with each box's
  /// first line and that level (B8).
  Future<List<({String page, String box, String name, StewardLevel level})>> aiUnconfirmedAutoCommits(StewardHit hit);

  /// Applies a write (the 0106 rules without ownership and the page setting).
  /// [recheck] says whether the code still holds and the client is still
  /// there (null) or why not; call it right before the change. [confirm],
  /// when not null, asks the user about this write once the write is known to
  /// be valid: null if allowed, else the refusal (`not_approved`, or `busy`
  /// when no question can be asked now). [onAsked] hears `true` when
  /// [confirm] starts and `false` when it returns. Waiting for the load ends at
  /// [deadline].
  Future<AiLinkResponse> aiWriteBox(
    AiLinkWriteBox request,
    AiCode code, {
    required DateTime deadline,
    required AiLinkCode? Function() recheck,
    Future<AiLinkCode?> Function()? confirm,
    void Function(bool open)? onAsked,
  });
}

/// Where an Organize code lives: the binder file's steward settings (curator
/// stage 1), or a steward box not yet moved there (0239).
class StewardHit {
  const StewardHit({
    required this.binderId,
    required this.binderTitle,
    required this.data,
    required this.code,
    String? stewardId,
    this.pageId,
    this.box,
    this.binderPath,
    this.blocked,
    this.migratedPage,
    this.migratedBox,
  }) : stewardId = stewardId ?? '';

  final String binderId;
  final String binderTitle;

  /// The id the code is bound to: the box's id, or `steward.id`.
  final String stewardId;

  /// The steward box's page and record when the steward is still in a box;
  /// null when it is in the binder file.
  final String? pageId;
  final BoxRecord? box;

  /// The binder's folder, for a steward in the binder file.
  final String? binderPath;

  /// What grants: rules, codes, tombstones (pending revocations included) and
  /// closed writes.
  final StewardBoxData data;
  final StewardCode code;

  /// Why the effective steward authorizes nothing now (rule 2 to 6), or null.
  final String? blocked;

  /// For a steward in the binder file: the page and id of the migrated steward
  /// box while it is there (its revocations still count, rule 3), else null.
  final String? migratedPage;
  final String? migratedBox;

  /// The steward is in the binder file.
  bool get inFile => box == null;

  /// The id an approval records for the code.
  String get boundId => box?.id ?? stewardId;
}

// expired: the question's own timer ended it while it was displayed; cutoffShown:
// the request's cutoff or deadline passed while it was displayed (both are
// missed, task 6). noTime: the deadline passed before the question was shown, or
// too little time was left to show it (the AI is told busy; nothing was missed
// on screen). none, noTime and cut leave no record.
enum _Answer { allowed, denied, none, noTime, cut, expired, cutoffShown }

/// What a steward's question about a note box's auto-commit or raised level
/// came to: [missed] means nobody answered while it was displayed; [unshown]
/// means the request's time ran out before it was.
enum AiConfirmAnswer { allowed, denied, missed, unshown }

// What _ask learns that its caller doesn't know: the name it found for the target.
class _AskInfo {
  String? reachName;

  // True while the dialog is on screen (read synchronously at a cutoff).
  bool open = false;
}

// A write's place in line for its box. The write is applied only when every
// ticket ahead is done.
class _BoxTicket {
  _BoxTicket(this.prev, this.codeId);

  // The ticket ahead; null once it is done (or there was none).
  _BoxTicket? prev;
  final String codeId;
  final Completer<void> done = Completer<void>();

  // Whether this write's per-write question is open now.
  bool asking = false;
}

// The place a conditional write reserved on arrival, until the write uses or
// gives it back.
class _Reserved {
  _BoxTicket? ticket;
}

// A write of a code that isn't approved yet, in the order it arrived. Its
// ticket is given when the code is allowed.
class _Waiting {
  _Waiting(this.box);

  final String box;
  _BoxTicket? ticket;
}

/// Decides every `ai-link/2` request (invariant 4): the code, its expiry, its
/// role and target, the code's approval (asked once per code), the Writer
/// permission, the per-write question; then it
/// has the notebook act. It logs every request.
///
/// It never builds content: a read only gets a grant, and `noted_mcp` reads the
/// saved files itself.
class AiLinkAuthority {
  AiLinkAuthority({
    required this.service,
    required this.host,
    this.approver,
    this.timings = const AiLinkTimings(),
    this.merges,
    ApprovalAttention? attention,
  }) : attention = attention ?? ApprovalAttention();

  final AiAccessService service;

  /// Calls the user while a question waits and Noted isn't in front (task 6).
  final ApprovalAttention attention;
  final AiLinkHost host;

  /// The merge requests `merge_requests` and `propose_merge` work on; null:
  /// there are none (the ops answer with an empty list / `no_request`).
  final AiMergeService? merges;

  /// Shows the question to the user. Null: nobody can be asked, so anything
  /// that needs approval is refused.
  AiApprover? approver;

  final AiLinkTimings timings;

  // Code approvals being asked now, so one code asks once.
  final Map<String, Future<_Answer>> _pending = {};
  final Map<String, _AskInfo> _pendingShown = {};

  // Questions waiting (on screen or queued), by code id. Each code may have
  // [aiMaxPendingPromptsPerCode] of its own, and all codes together
  // [aiMaxPendingPrompts], so one code can't keep the others' questions out.
  // A request that joins a question already asked doesn't count.
  final Map<String, int> _waitingByCode = {};
  int _waiting = 0;

  bool _canWait(String codeId) =>
      _waiting < aiMaxPendingPrompts && (_waitingByCode[codeId] ?? 0) < aiMaxPendingPromptsPerCode;

  void _enter(String codeId) {
    _waiting++;
    _waitingByCode[codeId] = (_waitingByCode[codeId] ?? 0) + 1;
  }

  void _leave(String codeId) {
    _waiting--;
    final n = (_waitingByCode[codeId] ?? 1) - 1;
    if (n <= 0) {
      _waitingByCode.remove(codeId);
    } else {
      _waitingByCode[codeId] = n;
    }
  }

  // One question on screen at a time: each waits for the one before.
  Future<void> _promptTail = Future.value();

  // Codes whose last approval question was denied, until when.
  final Map<String, DateTime> _denied = {};

  // Codes the user denied (or left unanswered) at startup, so a closed-app
  // question isn't asked again in this run.
  final Set<String> _closedAsked = {};

  // The last ticket for each box, by box id: writes to one box are applied in
  // the order they arrived.
  final Map<String, _BoxTicket> _boxTail = {};

  // The writes of each code that isn't approved yet, in arrival order, until
  // the question about the code is answered.
  final Map<String, List<_Waiting>> _approvalOrder = {};

  // Takes the next place for [box]. Synchronous, so arrival order is ticket
  // order.
  _BoxTicket _take(String box, String codeId) {
    final prev = _boxTail[box];
    final mine = _BoxTicket(prev, codeId);
    _boxTail[box] = mine;
    if (prev != null) {
      unawaited(
        prev.done.future.then((_) {
          mine.prev = null;
        }),
      );
    }
    return mine;
  }

  // Gives the place back: [mine] is done once every ticket ahead is done, so a
  // write that gave up early still holds the places behind it back.
  void _release(String box, _BoxTicket mine) {
    mine.asking = false;
    void finish() {
      if (!mine.done.isCompleted) mine.done.complete();
      if (identical(_boxTail[box], mine)) _boxTail.remove(box);
    }

    final prev = mine.prev;
    if (prev == null || prev.done.isCompleted) {
      finish();
    } else {
      unawaited(prev.done.future.then((_) => finish()));
    }
  }

  // Whether a ticket of the same code ahead of [mine] has its question open.
  bool _askingAhead(_BoxTicket mine) {
    for (var t = mine.prev; t != null; t = t.prev) {
      if (!t.done.isCompleted && t.codeId == mine.codeId && t.asking) return true;
    }
    return false;
  }

  Duration _remaining(DateTime deadline) {
    final d = deadline.difference(DateTime.now());
    return d.isNegative ? Duration.zero : d;
  }

  /// Answers [request]. [clientOpen] says whether the client is still
  /// connected; a write is not applied once it isn't.
  ///
  /// A request that rests on the grants of this computer stops the same way once
  /// they aren't at the revision it names: every check right before a change
  /// asks `open` first (discovery R-3).
  Future<AiLinkResponse> handle(AiLinkRequest request, {bool Function()? clientOpen}) async {
    // A write that names `expect_revision` has its code verified on the saved
    // pages, which is slow: its place in line for its box is reserved on arrival,
    // before that read, so a later write with the same code does not pass it. A
    // reservation not used (the code is refused, or isn't approved yet) is given
    // back; the places behind it still wait for the ones ahead.
    final reserved = _Reserved();
    if (request is AiLinkWriteBox && request.expectRevision != null) {
      final id = parseAiToken(request.code)?.id;
      if (id != null) reserved.ticket = _take(request.box, id);
    }
    try {
      return await _handleOnGrants(request, clientOpen ?? () => true, reserved);
    } finally {
      final t = reserved.ticket;
      if (t != null && request is AiLinkWriteBox) _release(request.box, t);
    }
  }

  Future<AiLinkResponse> _handleOnGrants(AiLinkRequest request, bool Function() client, _Reserved reserved) async {
    if (request.grants == null) return _handle(request, client, reserved);
    final r = await _handle(request, () => client() && _grantsStand(request), reserved);
    if (r is AiLinkError && r.code == AiLinkCode.busy && r.message == AiLinkCode.busy.defaultMessage && !_grantsStand(request)) {
      return AiLinkResponse.error(AiLinkCode.busy, localGrantsChangedText);
    }
    return r;
  }

  // Whether the grants file still has the revision [request] rests on, and no
  // folder it goes to was found to be another one than was chosen (the host
  // looks at that, where it knows the folder).
  bool _grantsStand(AiLinkRequest request) =>
      !grantsFolderRefused(request) && grantsStandAt(service.aliases?.dir, request.grants);

  Future<AiLinkResponse> _handle(AiLinkRequest request, bool Function() open, _Reserved reserved) async {
    if (request is AiLinkMalformed) {
      return AiLinkResponse.error(AiLinkCode.badRequest, request.message);
    }
    final deadline = DateTime.now().add(timings.deadline);
    if (request is AiLinkSteward) return _steward(request, deadline, open);
    // A write that names `expect_revision` is judged on the saved pages (0264):
    // its code is looked up there, under their saved ancestry.
    final persisted = request is AiLinkWriteBox && request.expectRevision != null;
    final first = await _verify(request.code, persisted: persisted);
    // An Organize code reads as a binder Reader (0239): the pages its steward
    // reaches.
    if (first.error == AiLinkCode.badCode && request is AiLinkAccess) {
      final steward = await _verifySteward(request.code);
      if (steward.error == null) return _stewardAccess(request, deadline, open);
    }
    if (first.error != null) {
      final known = first.known;
      if (known != null) _log(request, known, first.error!.wire);
      return AiLinkResponse.error(first.error!, first.why);
    }
    var code = first.code!;
    var hit = first.hit;

    AiLinkResponse done(AiLinkResponse r) {
      _log(request, code, r is AiLinkError ? r.wireCode : 'ok', duplicate: r is AiLinkWritten && r.duplicate);
      return r;
    }

    final misfit = _fit(code, request, hit);
    if (misfit != null) return done(AiLinkResponse.error(misfit));

    // A write takes its place in line for its box now, so arrival order is
    // kept. A code that isn't approved yet gets its places when it is allowed.
    _BoxTicket? ticket;
    _Waiting? waiting;
    if (request is AiLinkWriteBox) {
      final early = reserved.ticket;
      reserved.ticket = null;
      if (code.isApproved) {
        ticket = early ?? _take(request.box, code.id);
      } else {
        // Not approved: it takes its places when it is allowed (the reservation
        // would hold the writes behind it while the question is open).
        if (early != null) _release(request.box, early);
        waiting = _Waiting(request.box);
        (_approvalOrder[code.id] ??= []).add(waiting);
      }
    }
    try {
      if (!code.isApproved) {
        final refusal = await _approveCode(_appName(request), code, deadline, waiting: waiting);
        // Revoked or expired while the question was open: refuse.
        final again = await _verify(request.code, persisted: persisted);
        if (again.error != null) {
          final known = again.known ?? code;
          _log(request, known, again.error!.wire);
          return AiLinkResponse.error(again.error!, again.why);
        }
        code = again.code!;
        hit = again.hit;
        if (refusal != null) return done(AiLinkResponse.error(refusal));
        try {
          final h = hit;
          if (h != null) {
            // Approved on this machine only, under the box's settings as they
            // are now (0115, B7, B8).
            service.store.approveLocal(code.id, grantedUnder: AiGrantedUnder.of(h.access), box: h.box.id, page: h.pageId);
          } else {
            service.store.approveCode(code.id);
          }
          service.changed();
        } on Object {
          return done(AiLinkResponse.error(AiLinkCode.busy));
        }
      } else if (hit != null && _loosened(code, hit)) {
        // Approved here, but the box's settings were loosened on another
        // computer since: asked again before anything is done (B8).
        final refusal = await _approveCode(_appName(request), code, deadline, waiting: waiting, settingsChanged: true);
        final again = await _verify(request.code, persisted: persisted);
        if (again.error != null) {
          final known = again.known ?? code;
          _log(request, known, again.error!.wire);
          return AiLinkResponse.error(again.error!, again.why);
        }
        code = again.code!;
        hit = again.hit;
        if (refusal != null) return done(AiLinkResponse.error(refusal));
        try {
          if (hit != null) service.store.setGrantedUnder(code.id, AiGrantedUnder.of(hit.access));
          service.changed();
        } on Object {
          return done(AiLinkResponse.error(AiLinkCode.busy));
        }
      }
      try {
        final h = hit;
        if (h != null) {
          service.store.recordLocalUse(code.id, box: h.box.id, page: h.pageId);
        } else {
          service.store.recordUse(code.id);
        }
      } on Object {
        return done(AiLinkResponse.error(AiLinkCode.busy));
      }

      final AiLinkResponse response;
      switch (request) {
        case AiLinkWriteBox():
          final mine = ticket ?? waiting!.ticket!;
          ticket = mine;
          response = await _write(request, code, deadline, open, mine);
        case AiLinkAccess():
          response = await _access(request, code, deadline, open);
        case AiLinkDescribeCode():
          response = AiLinkResponse.described(
            kind: code.target.kindName,
            id: code.target.id,
            role: code.roleName,
            expires: code.expires?.toUtc().toIso8601String(),
          );
        case AiLinkMergeRequests():
          response = await _mergeRequests(request, code, deadline, open);
        case AiLinkProposeMerge():
          response = await _proposeMerge(request, code, deadline, open);
        case AiLinkSteward():
        case AiLinkMalformed():
          response = AiLinkResponse.error(AiLinkCode.badRequest);
      }
      return done(response);
    } finally {
      final held = ticket ?? waiting?.ticket;
      if (held != null && request is AiLinkWriteBox) _release(request.box, held);
    }
  }

  // Checks the code as it is now: an older build's code against the store,
  // else a code that lives in an AI box's settings (0239), found by the host
  // and composed with this machine's local row. [hit] is set for the latter.
  Future<({AiCode? code, AiCode? known, AiLinkCode? error, DocCodeHit? hit, String? why})> _verify(String text, {bool persisted = false}) async {
    final legacy = _verifyLegacy(text);
    final moved = legacy.code != null && isMovedToDocument(legacy.code!);
    // An older build's code, unless its box has moved it into its settings. One
    // the box's settings already hold but not yet marked moved (a crash between
    // the migration's commit and the mark) is held to the record where the page
    // is read ([Notebook._aiGate]).
    if (!moved && legacy.error != AiLinkCode.badCode) {
      return (code: legacy.code, known: legacy.known, error: legacy.error, hit: null, why: null);
    }
    final id = parseAiToken(text)?.id;
    final DocCodeHit? hit;
    try {
      hit = id == null ? null : await host.aiFindCode(id, persisted: persisted);
    } on AiLookupBusy catch (e) {
      // The box is being issued a Writer code: nothing is accepted until the app has taken it in.
      return (code: null, known: null, error: AiLinkCode.busy, hit: null, why: e.message);
    }
    if (hit == null) return (code: null, known: null, error: AiLinkCode.badCode, hit: null, why: null);
    final AiLocalRow? row;
    try {
      final doc = service.store.read();
      // Revoked here before it was migrated: stays refused.
      if (doc.code(id!)?.isRevoked == true) return (code: null, known: null, error: AiLinkCode.badCode, hit: null, why: null);
      row = doc.localRow(id);
    } on Object {
      return (code: null, known: null, error: AiLinkCode.busy, hit: null, why: null);
    }
    final code = hit.toAiCode(row);
    final v = verifyAiCode(text, [code], DateTime.now());
    if (v.ok) return (code: code, known: null, error: null, hit: hit, why: null);
    if (v.failure == AiCodeFailure.expired) return (code: null, known: code, error: AiLinkCode.expired, hit: null, why: null);
    return (code: null, known: null, error: AiLinkCode.badCode, hit: null, why: null);
  }

  // Whether the box's Writer settings now are looser than those [code] was
  // approved under on this machine (B8). A row without a record counts as
  // approved under the narrowest settings.
  bool _loosened(AiCode code, DocCodeHit hit) {
    try {
      return service.store.read().grantedUnderOf(code.id, hit.box.id).loosenedBy(AiGrantedUnder.of(hit.access));
    } on Object {
      return true;
    }
  }

  // The steward (0239) ---------------------------------------------------------

  static const Set<String> _stewardReads = {'steward_info', 'list_binder', 'read_inbox'};

  // An Organize code as its steward box holds it now, composed with this
  // machine's approval; or the refusal.
  Future<({StewardHit? hit, AiCode? code, AiLinkCode? error})> _verifySteward(String text) async {
    final id = parseAiToken(text)?.id;
    if (id == null) return (hit: null, code: null, error: AiLinkCode.badCode);
    final hit = await host.aiFindStewardCode(id);
    if (hit == null) return (hit: null, code: null, error: AiLinkCode.badCode);
    final StewardApproval? approval;
    try {
      approval = service.store.read().stewardApproval(id);
    } on Object {
      return (hit: null, code: null, error: AiLinkCode.busy);
    }
    final code = hit.code.toAiCode(local: approval?.asLocalRow, revoked: hit.data.revoked.contains(id));
    final v = verifyAiCode(text, [code], DateTime.now());
    // A blocked steward authorizes nothing (curator stage 1): busy, once the key
    // matched.
    if (v.ok && hit.blocked != null) return (hit: null, code: code, error: AiLinkCode.busy);
    if (v.ok) return (hit: hit, code: code, error: null);
    return (hit: null, code: code, error: v.failure == AiCodeFailure.expired ? AiLinkCode.expired : AiLinkCode.badCode);
  }

  // A steward tool: the Organize code, its approval on this machine (asked once
  // per code, 0115), then a read is granted (the server renders the saved
  // files) or a write is carried out by the notebook.
  Future<AiLinkResponse> _steward(AiLinkSteward req, DateTime deadline, bool Function() open) async {
    final first = await _verifySteward(req.code);
    final known = first.code;
    AiLinkResponse done(AiLinkResponse r) {
      if (known != null) _log(req, known, r is AiLinkError ? r.wireCode : 'ok');
      return r;
    }

    if (first.error != null) return first.error == AiLinkCode.badCode ? AiLinkResponse.error(first.error!) : done(AiLinkResponse.error(first.error!));
    var hit = first.hit!;
    var code = first.code!;
    final invalid = await host.aiStewardValidity(hit);
    // steward_info still answers with two steward boxes, as the server does.
    final box = hit.box;
    if (invalid != null && !(invalid == AiLinkCode.notWritable && req.stewardOp == 'steward_info' && !(box != null && blocksAiWrite(box)))) {
      return done(AiLinkResponse.error(invalid, invalid == AiLinkCode.conflict && box != null ? aiConflictText(box) : null));
    }
    if (!code.isApproved) {
      final refusal = await _approveCode(_appName(req), code, deadline, stewardBinder: hit.binderTitle);
      final again = await _verifySteward(req.code);
      if (again.error != null) return done(AiLinkResponse.error(again.error!));
      hit = again.hit!;
      code = again.code!;
      if (refusal != null) return done(AiLinkResponse.error(refusal));
      try {
        service.store.approveSteward(code.id, binder: hit.binderId, box: hit.boundId, closedWrites: hit.data.closedWrites);
        service.changed();
      } on Object {
        return done(AiLinkResponse.error(AiLinkCode.busy));
      }
    }
    if (!open()) return done(AiLinkResponse.error(AiLinkCode.busy));
    if (_stewardReads.contains(req.stewardOp)) return done(const AiLinkStewardDone({'granted': true}));
    final h = hit;
    AiLinkCode? recheck() {
      if (!open()) return AiLinkCode.busy;
      try {
        if (service.store.read().stewardApproval(h.code.id)?.isApproved != true) return AiLinkCode.notApproved;
      } on Object {
        return AiLinkCode.busy;
      }
      return null;
    }

    if (req.stewardOp == 'request_writer_code') {
      return done(await _requestWriterCodes(req, h, code, deadline, recheck));
    }
    return done(
      await host.aiStewardWrite(
        req.stewardOp,
        req.args,
        h,
        recheck: recheck,
        request: req,
        confirmAutoCommit: (name, level, {replaceIn}) =>
            _askAutoCommit(_appName(req), code, name, level, deadline, key: _boxKey(req.args['page_id'], req.args['box_id']), replaceIn: replaceIn),
      ),
    );
  }

  // The request's cutoff: its answer goes out this long before its deadline
  // (the link's `timings.deadline`, below the client's own limit), so the client
  // is still there to take it.
  static const Duration cutoffMargin = Duration(seconds: 5);

  // A queued question is not shown with less than this left to its request's cutoff.
  static const Duration minShown = Duration(seconds: 1);

  // A steward's request for Writer codes (0108, 0115): the boxes are checked,
  // the user is asked once for all of them, and on Allow each box is issued in
  // order, as its own page write that publishes the page file first (the app
  // commits nothing in memory before). The whole request is raced against the
  // cutoff: at the cutoff `abandoned` is set (every later last check answers
  // busy) and the answer is read from the plans, with every code recorded by
  // then; a job still running goes on in the background and ends by itself. The
  // codes are in the answer to this request only; the log holds ids.
  Future<AiLinkResponse> _requestWriterCodes(
    AiLinkSteward req,
    StewardHit hit,
    AiCode stewardCode,
    DateTime deadline,
    AiLinkCode? Function() recheck,
  ) async {
    final asks = _writerCodeAsks(req.args);
    if (asks is AiLinkError) return asks;
    final batch = req.args.containsKey('boxes');
    final wanted = asks as List<AiWriterCodeAsk>;
    // One question per code: a second request while one waits is busy at once.
    // Taken before anything is awaited, so two requests can't both pass.
    if (!_canWait(stewardCode.id)) return AiLinkResponse.error(AiLinkCode.busy);
    _enter(stewardCode.id);
    // The request's clock. The timer's callback sets the flag synchronously.
    var abandoned = false;
    final cut = Completer<void>();
    // Whether a question was on screen when the cutoff came: then nobody answered
    // in time (timeout), else the request only ran out of time (busy).
    final shown = _AskInfo();
    var shownAtCutoff = false;
    void giveUp() {
      abandoned = true;
      if (shown.open) shownAtCutoff = true;
      if (!cut.isCompleted) cut.complete();
    }

    final until = deadline.subtract(cutoffMargin).difference(DateTime.now());
    Timer? timer;
    if (until <= Duration.zero) {
      giveUp();
    } else {
      timer = Timer(until, giveUp);
    }
    var plans = const <AiWriterCodePlan>[];
    // An answer the request decided before any box was issued (a refusal, a
    // denied question).
    AiLinkResponse? decided;
    var finished = false;

    Future<void> work() async {
      final cooling = _denied[stewardCode.id];
      if (cooling != null) {
        if (DateTime.now().isBefore(cooling)) {
          decided = AiLinkResponse.error(AiLinkCode.notApproved, stewardCodesRefusedText);
          return;
        }
        _denied.remove(stewardCode.id);
      }
      final check = await host.aiCheckWriterCodes(hit, wanted);
      final refused = check.error;
      if (refused != null) {
        final text = batch ? 'boxes[${check.index}]: ${refused.message}' : refused.message;
        decided = AiLinkResponse.error(refused.code, text);
        return;
      }
      // The request was answered while eligibility was checked: no question is shown.
      if (abandoned) return;
      final mine = check.plans;
      // The store of aliases is readable and a restricted file can be made, so a
      // broken store never retires a working Writer; and no name is taken from a
      // code that still works (0272). Before any question.
      final aliasRefusal = await _checkAliases(mine);
      if (aliasRefusal != null) {
        final text = batch ? 'boxes[${aliasRefusal.index}]: ${aliasRefusal.error.message}' : aliasRefusal.error.message;
        decided = AiLinkResponse.error(aliasRefusal.error.code, text);
        return;
      }
      if (abandoned) return;
      for (final p in mine) {
        p.abandoned = () => abandoned;
        p.onInFile = () {
          final id = p.inFileId;
          if (id != null) _logIssued(req, stewardCode, p, id);
        };
      }
      // A stored Organize loosened on another computer: confirmed first, one
      // question per such box (B8). A refusal answers not_permitted.
      for (var i = 0; i < mine.length; i++) {
        final p = mine[i];
        if (!p.needsConfirm) continue;
        final confirmed = await _ask(
          codeId: stewardCode.id,
          app: _cleanName(req.app),
          write: true,
          label: stewardCode.label,
          perWrite: false,
          deadline: deadline,
          target: stewardCode.target,
          autoCommitName: _cleanField(p.boxName).isEmpty ? 'empty' : _cleanField(p.boxName, ellipsis: true),
          autoCommitLevel: StewardLevel.organize,
          missedKey: _boxKey(p.ask.page, p.ask.box),
          cut: cut.future,
          cutoffAt: deadline.subtract(cutoffMargin),
          shown: shown,
        );
        if (confirmed == _Answer.cut || abandoned) return;
        if (confirmed == _Answer.noTime) {
          decided = AiLinkResponse.error(AiLinkCode.busy);
          return;
        }
        if (confirmed == _Answer.expired || confirmed == _Answer.cutoffShown) {
          decided = AiLinkResponse.error(AiLinkCode.timeout);
          return;
        }
        if (confirmed != _Answer.allowed) {
          final text = batch ? 'boxes[$i]: $stewardCodesNotOrganizeText' : stewardCodesNotOrganizeText;
          decided = AiLinkResponse.error(AiLinkCode.notPermitted, text);
          return;
        }
        try {
          p.confirmHere?.call();
        } on Object {
          decided = AiLinkResponse.error(AiLinkCode.busy);
          return;
        }
      }
      plans = mine;
      final rows = [
        for (final p in mine)
          AiWriterCodeRow(
            box: _cleanField(p.boxName).isEmpty ? 'empty' : _cleanField(p.boxName, ellipsis: true),
            page: _cleanField(p.pageTitle, ellipsis: true),
            label: _cleanField(p.ask.label),
            permission: p.ask.permission,
            closedWrites: p.ask.closedWrites,
            replacesWriter: p.writerIds.isNotEmpty,
            alias: p.ask.alias,
          ),
      ];
      final answer = await _ask(
        codeId: stewardCode.id,
        app: _cleanName(req.app),
        write: true,
        label: stewardCode.label,
        perWrite: false,
        deadline: deadline,
        target: stewardCode.target,
        stewardBinder: hit.binderTitle,
        writerCodes: rows,
        missedKey: jsonEncode([
          for (final p in mine) jsonEncode([p.ask.page, p.ask.box, p.ask.permission.name, p.ask.closedWrites]),
        ]..sort()),
        cut: cut.future,
        cutoffAt: deadline.subtract(cutoffMargin),
        shown: shown,
      );
      if (answer == _Answer.cut) return; // abandoned: no cooldown, nothing decided
      // Only a Deny (or no way to ask) starts the pause; a miss does not, and a
      // question never shown is busy.
      if (answer == _Answer.noTime) {
        decided = AiLinkResponse.error(AiLinkCode.busy);
        return;
      }
      if (answer == _Answer.expired || answer == _Answer.cutoffShown) {
        decided = AiLinkResponse.error(AiLinkCode.timeout);
        return;
      }
      if (answer == _Answer.denied || answer == _Answer.none) _denied[stewardCode.id] = DateTime.now().add(timings.denyCooldown);
      if (answer != _Answer.allowed) {
        decided = AiLinkResponse.error(AiLinkCode.notApproved, stewardCodesRefusedText);
        return;
      }
      for (final p in mine) {
        // The cutoff passed, or the client is gone: this box and the rest are
        // not started (busy in the answer).
        if (abandoned || recheck() != null) {
          if (!_grantsStand(req)) p.refusal ??= AiLinkError(AiLinkCode.busy, localGrantsChangedText);
          continue;
        }
        try {
          final r = await host.aiStewardWrite(
            'request_writer_code',
            {'page_id': p.ask.page, 'box_id': p.ask.box},
            hit,
            recheck: recheck,
            writerCode: p,
            request: req,
          );
          if (r is AiLinkError && p.recordedToken == null) {
            p.refusal ??= r.code == AiLinkCode.busy && !_grantsStand(req) ? AiLinkError(AiLinkCode.busy, localGrantsChangedText) : r;
          }
        } on Object catch (e, s) {
          // A job that throws, in time or after the answer: a refusal for the
          // box unless a code was recorded (that one stays). Ids only.
          debugPrint('request_writer_code: the job of box ${p.ask.box} on page ${p.ask.page} ended with an error (${e.runtimeType})');
          assert(() {
            debugPrint('$s');
            return true;
          }());
          if (p.recordedToken == null) p.refusal ??= AiLinkError(AiLinkCode.busy);
        }
      }
    }

    try {
      final done = work().then<void>(
        (_) {
          finished = true;
        },
        onError: (Object e) {
          finished = true;
          debugPrint('request_writer_code ended with an error (${e.runtimeType})');
        },
      );
      await Future.any<void>([done, cut.future]);
      final early = decided;
      if (finished && early != null) return early;
      // The answer: what the plans hold now.
      // The question was on screen at the cutoff: nobody answered, nothing was issued.
      if (shownAtCutoff) return AiLinkResponse.error(AiLinkCode.timeout);
      if (plans.isEmpty) return AiLinkResponse.error(AiLinkCode.busy, 'The request ran out of time. Ask again.');
      return AiLinkStewardDone({
        'codes': [for (final p in plans) _writerCodeEntry(p)],
        'use': 'Pass each alias to the AI that should write the box, as code_alias. Noted holds the code; you never see it.',
      });
    } finally {
      timer?.cancel();
      _leave(stewardCode.id);
    }
  }

  // The alias checks before the question (0272): the store, then each box's
  // name. A name is refused when a live, expired or not-found code holds it,
  // unless it is the alias of the same box's Writer (which issuing retires). The
  // code id seen here is the one the save compares with.
  Future<({int index, AiLinkError error})?> _checkAliases(List<AiWriterCodePlan> plans) async {
    final s = service.aliases;
    if (s == null) {
      return (index: 0, error: AiLinkError(AiLinkCode.notWritable, "Noted can't save names for an AI on this computer, because it can't find the folder to keep them in, so it issues no codes for an AI here. Tell the user to open Noted's settings and copy a code by hand."));
    }
    final status = s.check();
    if (status != AiAliasSave.saved) {
      return (index: 0, error: AiLinkError(AiLinkCode.busy, AiAccessService.aliasFailureText(status)));
    }
    final file = s.read();
    for (var i = 0; i < plans.length; i++) {
      final p = plans[i];
      final held = file.named(p.ask.alias);
      if (held == null) {
        // An entry Noted can't read is kept and its name isn't free.
        if (file.has(p.ask.alias)) return (index: i, error: AiLinkError(AiLinkCode.badRequest, stewardCodesAliasTakenText));
        p.aliasSeenId = null;
        continue;
      }
      final id = held.codeId;
      if (id != null && p.writerIds.contains(id)) {
        p.aliasSeenId = id;
        continue;
      }
      final state = id == null ? AiAliasCodeState.notFound : await service.aliasCodeState(id);
      if (state != AiAliasCodeState.revoked) {
        return (index: i, error: AiLinkError(AiLinkCode.badRequest, stewardCodesAliasTakenText));
      }
      p.aliasSeenId = id;
    }
    return null;
  }

  // One box's entry in the answer: its alias once saved, its own refusal, or
  // busy (not started, or not recorded in time). The code never leaves the app.
  Map<String, Object?> _writerCodeEntry(AiWriterCodePlan p) {
    final entry = <String, Object?>{'page': p.ask.page, 'box': p.ask.box};
    final retired = p.writerIds.isNotEmpty ? ' The earlier Writer code is already retired.' : '';
    if (p.recordedToken != null) {
      switch (p.aliasProgress) {
        case AiAliasProgress.saved:
          return {...entry, 'alias': p.ask.alias};
        case AiAliasProgress.revoked:
          return {
            ...entry,
            'refused': AiLinkCode.saveFailed.wire,
            'message': "The alias couldn't be saved, so the new code was revoked.$retired",
          };
        case AiAliasProgress.leftOver:
          return {
            ...entry,
            'refused': AiLinkCode.saveFailed.wire,
            'message': "The alias couldn't be saved and the new code couldn't be revoked. A code nobody holds is left: revoke it in Noted.$retired",
          };
        case AiAliasProgress.pending:
          return {
            ...entry,
            'refused': AiLinkCode.busy.wire,
            'message': p.writerIds.isNotEmpty ? 'Not confirmed: check in Noted. Whether the earlier Writer code is retired is not known.' : 'Not confirmed: check in Noted.',
          };
      }
    }
    final e = p.refusal;
    if (e != null) return {...entry, 'refused': e.code.wire, 'message': e.message};
    return {...entry, 'refused': AiLinkCode.busy.wire, 'message': 'Not issued: the request ran out of time. Ask again.'};
  }

  // The boxes a request_writer_code names: one in the arguments, or a list in
  // `boxes`. A [AiLinkError] (bad_request) when anything is malformed.
  Object _writerCodeAsks(Map<String, Object?> args) {
    AiLinkError bad(String m) => AiLinkError(AiLinkCode.badRequest, m);
    final raw = args['boxes'];
    final single = ['page_id', 'box_id', 'alias', 'label', 'permission', 'closed_writes'].any(args.containsKey);
    if (raw != null && single) return bad('Give either boxes or one box (page_id, box_id, alias, label, permission, closed_writes), not both.');
    if (raw != null && raw is! List) return bad('boxes must be a list.');
    final list = raw == null ? [args] : (raw as List);
    if (list.isEmpty) return bad('boxes is empty.');
    if (list.length > stewardWriterCodesMax) return bad('At most $stewardWriterCodesMax boxes in one request.');
    final out = <AiWriterCodeAsk>[];
    final seen = <String, int>{};
    final seenAlias = <String, int>{};
    for (var i = 0; i < list.length; i++) {
      final e = list[i];
      final at = raw == null ? '' : 'boxes[$i]: ';
      if (e is! Map) return bad('${at}each box must be an object.');
      final page = e['page_id'];
      final box = e['box_id'];
      final label = e['label'];
      final permission = e['permission'];
      final closed = e['closed_writes'];
      final aliasArg = e['alias'];
      if (page is! String || page.isEmpty || box is! String || box.isEmpty) return bad('${at}page_id and box_id are required.');
      if (label is! String || _cleanField(label).isEmpty) return bad('${at}label is required.');
      final p = permission is String ? AiWriterPermission.values.where((v) => v.wire == permission).firstOrNull : null;
      if (p == null) return bad('${at}permission must be "append", "edit" or "full".');
      if (closed is! bool) return bad('${at}closed_writes must be true or false.');
      // Each box takes an alias: the code never crosses the link (0272). A server
      // older than this app sends none.
      if (aliasArg == null) return bad('$at$stewardCodesAliasMissingText');
      final alias = aliasArg is String ? cleanAiAliasName(aliasArg) : null;
      if (alias == null) return bad('${at}alias: $aiAliasNameRule');
      if (isLocalReaderAlias(alias)) return bad('${at}alias: $aliasReservedText');
      final sameAlias = seenAlias[alias];
      if (sameAlias != null) return bad('${at}repeats the alias of boxes[$sameAlias]: each box needs its own alias.');
      seenAlias[alias] = i;
      final key = '$page\u0000$box';
      final first = seen[key];
      if (first != null) return bad('${at}repeats boxes[$first]: the same box twice.');
      seen[key] = i;
      out.add(AiWriterCodeAsk(page: page, box: box, label: _cleanField(label), permission: p, closedWrites: closed, alias: alias));
    }
    return out;
  }

  // A text from the steward or a page, fit to show on its own line: control
  // characters to spaces, format characters removed, runs of combining marks
  // dropped, whitespace collapsed, at most 80 characters (by grapheme).
  String _cleanField(String raw, {bool ellipsis = false}) {
    var n = cleanAiAppName(raw, fallback: '').replaceAll(RegExp(r'\p{Mn}{3,}', unicode: true), '');
    n = n.replaceAll(RegExp(r'\s+'), ' ').trim();
    final chars = n.characters;
    if (chars.length > 80) n = '${chars.take(80).toString().trimRight()}${ellipsis ? '…' : ''}';
    return n;
  }

  // The activity of an issued box: the new code's id, who asked and that the
  // user allowed it. Ids only, never a key.
  void _logIssued(AiLinkSteward req, AiCode stewardCode, AiWriterCodePlan p, String id) {
    try {
      service.log.append(
        AiActivityEntry(
          time: DateTime.now().toUtc(),
          code: id,
          target: AiCodeTarget.box(p.ask.box, page: p.ask.page),
          op: 'steward_code',
          app: _appName(req),
          label: p.ask.label,
          result: 'ok',
          extra: {'steward': stewardCode.id, 'approvedBy': 'user'},
        ),
      );
      service.changed();
    } on Object {
      // The log is a convenience.
    }
  }

  // A read with an Organize code: approved as a steward (asked once per code),
  // then the binder's pages its steward reaches, as a binder Reader code would
  // read them; the server renders the saved files.
  Future<AiLinkResponse> _stewardAccess(AiLinkAccess req, DateTime deadline, bool Function() open) async {
    var v = await _verifySteward(req.code);
    if (v.error != null) return AiLinkResponse.error(v.error!);
    var code = v.code!;
    AiLinkResponse done(AiLinkResponse r) {
      _log(req, code, r is AiLinkError ? r.wireCode : 'ok');
      return r;
    }

    // The same validity as every steward tool (B5).
    final invalid = await host.aiStewardValidity(v.hit!);
    if (invalid != null) return done(AiLinkResponse.error(invalid));

    if (!code.isApproved) {
      final hit = v.hit!;
      final refusal = await _approveCode(_appName(req), code, deadline, stewardBinder: hit.binderTitle);
      v = await _verifySteward(req.code);
      if (v.error != null) return done(AiLinkResponse.error(v.error!));
      code = v.code!;
      if (refusal != null) return done(AiLinkResponse.error(refusal));
      try {
        service.store.approveSteward(code.id, binder: hit.binderId, box: hit.boundId, closedWrites: hit.data.closedWrites);
        service.changed();
      } on Object {
        return done(AiLinkResponse.error(AiLinkCode.busy));
      }
    }
    if (!await host.aiWaitLoaded(_remaining(deadline))) return done(AiLinkResponse.error(AiLinkCode.busy));
    if (!open()) return done(AiLinkResponse.error(AiLinkCode.busy));
    if (req.action == AiLinkAction.readBox || req.action == AiLinkAction.readPage || req.action == AiLinkAction.listPages || req.action == AiLinkAction.search) {
      return done(AiLinkResponse.granted(AiLinkPagesGrant(pages: host.aiReadablePages(AiCodeTarget.binder(v.hit!.binderId)))));
    }
    return done(AiLinkResponse.error(AiLinkCode.wrongRole));
  }

  // Asks whether the steward of [code] may add to the note box named [name],
  // whose auto-commit was set on another computer (B8). [AiConfirmAnswer.missed]:
  // a displayed question nobody answered; [AiConfirmAnswer.unshown]: no room or time
  // to ask (busy, not a refusal). With [replaceIn], the box's id, it asks about
  // the right to replace the user's text there.
  Future<AiConfirmAnswer> _askAutoCommit(String app, AiCode code, String name, StewardLevel level, DateTime deadline, {required String key, bool closedApp = false, String? replaceIn}) async {
    if (!_canWait(code.id)) return AiConfirmAnswer.unshown;
    _enter(code.id);
    try {
      final answer = await _ask(
        codeId: code.id,
        app: app,
        write: true,
        label: code.label,
        perWrite: false,
        closedApp: closedApp,
        deadline: deadline,
        target: code.target,
        autoCommitName: name,
        autoCommitLevel: level,
        replaceIn: replaceIn,
        missedKey: key,
      );
      return switch (answer) {
        _Answer.allowed => AiConfirmAnswer.allowed,
        _Answer.expired || _Answer.cutoffShown => AiConfirmAnswer.missed,
        _Answer.noTime => AiConfirmAnswer.unshown,
        _ => AiConfirmAnswer.denied,
      };
    } finally {
      _leave(code.id);
    }
  }

  // The steward codes an AI app tried to use while Noted was closed (0239):
  // one not approved here is asked about ("wants to organize the binder"); one
  // approved while the steward box's closed writes were off, now on, is asked
  // about again (B8); and each note box whose auto-commit for it was set on
  // another computer is asked about (B8). Once per code per run, and not again
  // for entries older than the user's last answer.
  Future<void> _askPendingStewardCodes(List<AiMcpLogEntry> entries) async {
    final ids = <String>{
      for (final e in entries)
        if (e.op.startsWith('steward_')) e.code,
    };
    for (final id in ids) {
      if (_closedAsked.contains(id)) continue;
      final hit = await host.aiFindStewardCode(id);
      if (hit == null || hit.blocked != null || hit.data.revoked.contains(id)) continue;
      final StewardApproval? approval;
      try {
        approval = service.store.read().stewardApproval(id);
      } on Object {
        return;
      }
      final code = hit.code.toAiCode(local: approval?.asLocalRow);
      if (code.isExpired(DateTime.now())) continue;
      final since = approval?.answered;
      final latest = entries.where((e) => e.code == id && (since == null || e.time.isAfter(since))).lastOrNull;
      if (latest == null) continue;
      _closedAsked.add(id);
      final app = _cleanName(latest.app);
      final deadline = DateTime.now().add(timings.deadline);
      final loosened = approval != null && approval.isApproved && hit.data.closedWrites && !approval.grantedClosedWrites;
      if (approval == null || !approval.isApproved || loosened) {
        var answered = false;
        final refusal = await _approveCode(
          app,
          code,
          deadline,
          closedApp: true,
          settingsChanged: loosened,
          stewardBinder: loosened ? null : hit.binderTitle,
          onAnswer: (_) => answered = true,
        );
        if (answered) {
          try {
            service.store.markStewardAnswered(id, DateTime.now());
          } on Object {
            // Asked again next start.
          }
        }
        if (refusal != null) continue;
        try {
          service.store.approveSteward(id, binder: hit.binderId, box: hit.boundId, closedWrites: hit.data.closedWrites);
          service.changed();
        } on Object {
          continue;
        }
      }
      for (final b in await host.aiUnconfirmedAutoCommits(hit)) {
        if (await _askAutoCommit(app, code, b.name, b.level, DateTime.now().add(timings.deadline), key: _boxKey(b.page, b.box), closedApp: true) == AiConfirmAnswer.allowed) {
          try {
            service.store.confirmStewardLevelFor(binder: hit.binderId, steward: hit.boundId, page: b.page, box: b.box, level: b.level);
          } on Object {
            // Asked again next start.
          }
        }
      }
    }
  }

  // Checks an older build's code against the store as it is now.
  ({AiCode? code, AiCode? known, AiLinkCode? error}) _verifyLegacy(String text) {
    final v = service.store.verify(text);
    if (v.ok) return (code: v.code, known: null, error: null);
    switch (v.failure!) {
      case AiCodeFailure.unreadable:
        return (code: null, known: null, error: AiLinkCode.busy);
      case AiCodeFailure.expired:
        AiCode? known;
        final id = parseAiToken(text)?.id;
        try {
          for (final c in service.store.codes()) {
            if (c.id == id) known = c;
          }
        } on AiAccessUnreadable {
          known = null;
        }
        return (code: null, known: known, error: AiLinkCode.expired);
      case AiCodeFailure.badCode:
        return (code: null, known: null, error: AiLinkCode.badCode);
    }
  }

  // Whether the code still holds and the client is still there, as a refusal.
  // Synchronous, for the moment right before a change. A code that lives in a
  // box's settings is checked on the record itself by the host's gate; here
  // only the store it needs must still be readable.
  AiLinkCode? _recheck(String codeText, AiCode code, bool Function() open) {
    if (!open()) return AiLinkCode.busy; // nobody is waiting for the answer
    if (isDocumentCode(code)) {
      try {
        service.store.read();
      } on Object {
        return AiLinkCode.busy;
      }
      return null;
    }
    final v = _verifyLegacy(codeText);
    if (v.error != null) return v.error;
    return v.code!.id == code.id ? null : AiLinkCode.badCode;
  }

  // The same, after a wait: a code in the document is looked up again.
  Future<AiLinkCode?> _recheckAsync(String codeText, AiCode code, bool Function() open) async {
    if (!isDocumentCode(code)) return _recheck(codeText, code, open);
    final v = await _verify(codeText);
    if (!open()) return AiLinkCode.busy;
    if (v.error != null) return v.error;
    return v.code!.id == code.id ? null : AiLinkCode.badCode;
  }

  // The Writer permission of [box] for [code]: from the box's settings for a
  // code that lives there ([hit]), else from the store.
  AiWriterPermission _permission(AiCode code, String box, DocCodeHit? hit) =>
      hit != null ? hit.access.writerPermission : service.store.writerPermission(box);

  // Whether every write to [box] asks first, as it is now (0108). [persisted]:
  // the settings are read from the saved files, never the screen (a write that
  // names a revision is judged on the saved file).
  Future<bool> _askBefore(AiCode code, String box, {bool persisted = false}) async {
    if (!isDocumentCode(code)) {
      if (service.store.askBeforeWrite(box)) return true;
      // An unmarked migrated code (a crash before the mark): the box's
      // settings list it, so they may ask too; either one asking asks.
      return host.aiLegacyCodeAsks(code, box, persisted: persisted);
    }
    try {
      final hit = await host.aiFindCode(code.id, persisted: persisted);
      return hit?.access.askBeforeWrite ?? true;
    } on AiLookupBusy {
      return true; // the write is refused busy; the safe side meanwhile
    }
  }

  // The role and target against the op: the refusal, or null if it fits.
  AiLinkCode? _fit(AiCode code, AiLinkRequest req, DocCodeHit? hit) {
    switch (req) {
      case AiLinkWriteBox():
        if (!code.canWriteBox) return AiLinkCode.wrongRole;
        // The code's own box only; the same answer as a box that isn't there.
        if (req.box != code.target.id) return AiLinkCode.noBox;
        // Within the box's Writer permission, before anyone is asked.
        if (!_permission(code, req.box, hit).allows(req.mode)) return AiLinkCode.notPermitted;
        return null;
      case AiLinkAccess():
        if (!code.canRead) return AiLinkCode.wrongRole;
        if (code.target.kind == AiCodeTargetKind.box) {
          if (req.action != AiLinkAction.readBox) return AiLinkCode.wrongRole;
          if (req.target != code.target.id) return AiLinkCode.noBox;
        }
        return null;
      case AiLinkMergeRequests():
      case AiLinkProposeMerge():
        // A Reader is enough (it only proposes), but the code must be for
        // pages: a box code has no page to merge.
        final kind = code.target.kind;
        if (!code.canRead || (kind != AiCodeTargetKind.page && kind != AiCodeTargetKind.binder)) {
          return AiLinkCode.wrongRole;
        }
        return null;
      case AiLinkSteward():
        // An Organize code is handled apart ([_steward]); a box, page or
        // binder code is no steward code.
        return AiLinkCode.wrongRole;
      case AiLinkDescribeCode():
      case AiLinkMalformed():
        return null;
    }
  }

  // Asks about a code that isn't approved yet: null if the user allowed it,
  // else the refusal. One question per code, shared by every request of it; a
  // request that joins a question waits at most until its own [deadline].
  // [onAnswer] hears the user's Allow or Deny (not a timeout).
  Future<AiLinkCode?> _approveCode(
    String app,
    AiCode code,
    DateTime deadline, {
    bool closedApp = false,
    void Function(bool allowed)? onAnswer,
    _Waiting? waiting,
    bool settingsChanged = false,
    String? stewardBinder,
  }) async {
    try {
      final cooling = _denied[code.id];
      if (cooling != null) {
        if (DateTime.now().isBefore(cooling)) return AiLinkCode.notApproved;
        _denied.remove(code.id);
      }
      final key = code.id;
      var asking = _pending[key];
      if (asking == null) {
        // A new question: it takes one of the waiting places until answered.
        if (!_canWait(code.id)) return AiLinkCode.busy;
        _enter(code.id);
        final shown = _pendingShown[key] = _AskInfo();
        asking = _pending[key] = _ask(
          shown: shown,
          codeId: code.id,
          app: app,
          write: code.canWriteBox,
          label: code.label,
          target: code.target,
          perWrite: false,
          closedApp: closedApp,
          deadline: deadline,
          settingsChanged: settingsChanged,
          stewardBinder: stewardBinder,
        ).then((answer) {
          // Before any request that joined resumes: on Allow, the writes still
          // waiting get their places in the order they came; the list is
          // cleared whatever the answer.
          final order = _approvalOrder.remove(key);
          if (answer == _Answer.allowed && order != null) {
            for (final w in order) {
              w.ticket = _take(w.box, key);
            }
          }
          return answer;
        }).whenComplete(() {
          _pending.remove(key);
          _pendingShown.remove(key);
          _leave(code.id);
        });
      }
      // Its own deadline passed with the question on screen: nobody answered in
      // time (the question's own end writes the record).
      final answer = await asking.timeout(
        _remaining(deadline),
        onTimeout: () => (_pendingShown[key]?.open ?? false) ? _Answer.expired : _Answer.noTime,
      );
      if (answer == _Answer.denied) {
        _denied[code.id] = DateTime.now().add(timings.denyCooldown);
      }
      // The user's own Allow or Deny only.
      if (answer == _Answer.allowed || answer == _Answer.denied) onAnswer?.call(answer == _Answer.allowed);
      if (answer == _Answer.expired || answer == _Answer.cutoffShown) return AiLinkCode.timeout;
      // Never shown (its deadline passed while it waited): busy, not a refusal.
      if (answer == _Answer.noTime) return AiLinkCode.busy;
      return answer == _Answer.allowed ? null : AiLinkCode.notApproved;
    } finally {
      // This write's own entry never outlives its request, on any return.
      if (waiting != null) {
        final list = _approvalOrder[code.id];
        if (list != null) {
          list.remove(waiting);
          if (list.isEmpty) _approvalOrder.remove(code.id);
        }
      }
    }
  }

  /// Asks, once each, about the codes an AI app tried to use while Noted was
  /// closed: every code that exists, isn't expired and isn't approved, and has
  /// a `pending_approval` entry in the server's log newer than the code and
  /// newer than the user's last answer about it (so a Deny isn't asked again
  /// at every start). Call it after the notebook has loaded. A code asked
  /// about is not asked again in this run. Allow approves the code. The
  /// question is capped at [AiLinkTimings.approval], so live questions aren't
  /// kept waiting.
  Future<void> askPendingApprovals() async {
    if (approver == null) return;
    final List<String> ids;
    final Set<String> moved;
    try {
      final codes = service.store.codes();
      ids = [
        for (final c in codes)
          if (!isMovedToDocument(c)) c.id,
      ];
      moved = {
        for (final c in codes)
          if (isMovedToDocument(c)) c.id,
      };
    } on AiAccessUnreadable {
      return;
    }
    final entries = service.mcpLogEntries().where((e) => e.isPendingApproval).toList();
    if (entries.isEmpty) return;
    for (final id in ids) {
      // The code as it is now, in case it changed while earlier questions were open.
      final AiCode? code;
      try {
        code = service.store.codes().where((c) => c.id == id).firstOrNull;
      } on AiAccessUnreadable {
        return;
      }
      if (code == null || code.isRevoked || code.isApproved || code.isExpired(DateTime.now()) || _closedAsked.contains(id)) continue;
      final since = AiAccessService.pendingAnswered(code);
      AiMcpLogEntry? latest;
      for (final e in entries) {
        if (e.code != id || !e.time.isAfter(code.created)) continue;
        if (since != null && !e.time.isAfter(since)) continue;
        latest = e;
      }
      if (latest == null) continue;
      _closedAsked.add(id);
      var answered = false;
      final refusal = await _approveCode(
        _cleanName(latest.app),
        code,
        DateTime.now().add(timings.deadline),
        closedApp: true,
        onAnswer: (_) => answered = true,
      );
      if (answered) {
        try {
          service.markPendingAnswered(id, DateTime.now());
        } on Object {
          // Asked again next start.
        }
      }
      if (refusal != null) continue;
      try {
        // Revoked or expired while the question was open: nothing to approve.
        final still = service.store.codes().where((c) => c.id == id).firstOrNull;
        if (still == null || still.isRevoked || still.isExpired(DateTime.now())) continue;
        service.store.approveCode(id);
        service.changed();
      } on Object {
        // The store is busy or unreadable: asked again next start.
      }
    }
    await _askPendingDocumentCodes(entries, {
      ...moved,
      for (final e in entries)
        if (!ids.contains(e.code) && !e.op.startsWith('steward_')) e.code,
    });
    await _askPendingStewardCodes(entries);
  }

  // The same for codes that live in an AI box's settings (0239): one not yet
  // approved on this machine, or approved under settings that were loosened on
  // another computer since (B8), with a `pending_approval` entry newer than the
  // code's creation and the user's last answer.
  Future<void> _askPendingDocumentCodes(List<AiMcpLogEntry> entries, Set<String> candidates) async {
    for (final id in candidates) {
      if (_closedAsked.contains(id)) continue;
      final DocCodeHit? hit;
      try {
        hit = await host.aiFindCode(id);
      } on AiLookupBusy {
        continue;
      }
      if (hit == null) continue;
      final AiLocalRow? row;
      final AiGrantedUnder granted;
      try {
        final doc = service.store.read();
        row = doc.localRow(id);
        granted = doc.grantedUnderOf(id, hit.box.id);
      } on Object {
        return;
      }
      final code = hit.toAiCode(row);
      if (code.isRevoked || code.isExpired(DateTime.now())) continue;
      final loosened = code.isApproved && granted.loosenedBy(AiGrantedUnder.of(hit.access));
      if (code.isApproved && !loosened) continue;
      final since = row?.answered;
      AiMcpLogEntry? latest;
      for (final e in entries) {
        if (e.code != id || !e.time.isAfter(code.created)) continue;
        if (since != null && !e.time.isAfter(since)) continue;
        latest = e;
      }
      if (latest == null) continue;
      _closedAsked.add(id);
      var answered = false;
      final refusal = await _approveCode(
        _cleanName(latest.app),
        code,
        DateTime.now().add(timings.deadline),
        closedApp: true,
        settingsChanged: loosened,
        onAnswer: (_) => answered = true,
      );
      if (answered) {
        try {
          service.store.markAnswered(id, DateTime.now());
        } on Object {
          // Asked again next start.
        }
      }
      if (refusal != null) continue;
      // Looked up again: revoked or expired while the question was open.
      final DocCodeHit? still;
      try {
        still = await host.aiFindCode(id);
      } on AiLookupBusy {
        continue;
      }
      if (still == null || still.isRevoked) continue;
      try {
        final now = AiGrantedUnder.of(still.access);
        if (loosened) {
          service.store.setGrantedUnder(id, now);
        } else {
          service.store.approveLocal(id, grantedUnder: now, box: still.box.id, page: still.pageId);
        }
        service.changed();
      } on Object {
        // The store is busy or unreadable: asked again next start.
      }
    }
  }

  // The name comes from the client, and is shown to the user: control
  // characters become spaces, and format characters (bidi overrides,
  // zero-width) are dropped.
  String _appName(AiLinkRequest req) => _cleanName(req.app);

  String _cleanName(String? name) => cleanAiAppName(name);

  // What the code reaches, for the question: the kind in words and the name
  // apart (the AI box's first line, or the page's or binder's title: one line,
  // no control or format characters, runs of combining marks dropped, cut to 60
  // characters by grapheme). The lookup gets at most [limit], so a slow page
  // load can't hold the question; after that the old wording is used.
  Future<({String? reach, String? name})> _reach(AiCodeTarget target, Duration limit) async {
    const none = (reach: null, name: null);
    final kind = switch (target.kind) {
      AiCodeTargetKind.box => 'the AI box',
      AiCodeTargetKind.page => 'the page and its subpages',
      AiCodeTargetKind.binder => 'the binder',
      null => null,
    };
    if (kind == null) return none;
    final String? raw;
    try {
      raw = await host.aiTargetName(target).timeout(limit);
    } on Object {
      return none;
    }
    if (raw == null) return none;
    var n = cleanAiAppName(raw, fallback: '').replaceAll(RegExp(r'\p{Mn}{3,}', unicode: true), '');
    n = n.replaceAll(RegExp(r'\s+'), ' ').trim();
    final chars = n.characters;
    if (chars.length > 60) n = '${chars.take(60).toString().trimRight()}…';
    return (reach: kind, name: n);
  }

  // Shows one question, when it is its turn and while the request has time.
  // It counts for [attention] from here until it ends, and a displayed question
  // that nobody answered is recorded once, here (the log is device-local).
  Future<_Answer> _ask({
    required String codeId,
    required String app,
    required bool write,
    required String label,
    required bool perWrite,
    required DateTime deadline,
    required AiCodeTarget target,
    String? preview,
    int? writeLength,
    String? writeMode,
    bool closedApp = false,
    bool settingsChanged = false,
    String? stewardBinder,
    String? autoCommitName,
    StewardLevel autoCommitLevel = StewardLevel.write,
    String? replaceIn,
    List<AiWriterCodeRow>? writerCodes,
    // Exactly what is asked about, where the missed line can read the same for
    // another box or permission.
    String? missedKey,
    Future<void>? cut,
    DateTime? cutoffAt,
    _AskInfo? shown,
  }) async {
    if (approver == null) return _Answer.none;
    attention.started();
    final info = shown ?? _AskInfo();
    var answer = _Answer.none;
    try {
      answer = await _askShown(
        info: info,
        app: app,
        write: write,
        label: label,
        perWrite: perWrite,
        deadline: deadline,
        target: target,
        preview: preview,
        closedApp: closedApp,
        settingsChanged: settingsChanged,
        stewardBinder: stewardBinder,
        autoCommitName: autoCommitName,
        autoCommitLevel: autoCommitLevel,
        replaceOthers: replaceIn != null,
        writerCodes: writerCodes,
        cut: cut,
        cutoffAt: cutoffAt,
      );
      return answer;
    } finally {
      final missed = answer == _Answer.expired || answer == _Answer.cutoffShown;
      // Written before the flash is renewed, and never allowed to throw.
      if (missed) {
        _recordMissed(
          codeId: codeId,
          target: target,
          app: app,
          label: label,
          asked: _askedText(
            perWrite: perWrite,
            writeLength: writeLength,
            writeMode: writeMode,
            reachName: info.reachName,
            stewardBinder: stewardBinder,
            autoCommitName: autoCommitName,
            replaceIn: replaceIn,
            writerCodes: writerCodes,
          ),
          key: missedKey,
        );
      }
      attention.ended(missed: missed);
    }
  }

  Future<_Answer> _askShown({
    required _AskInfo info,
    required String app,
    required bool write,
    required String label,
    required bool perWrite,
    required DateTime deadline,
    required AiCodeTarget target,
    String? preview,
    bool closedApp = false,
    bool settingsChanged = false,
    String? stewardBinder,
    String? autoCommitName,
    StewardLevel autoCommitLevel = StewardLevel.write,
    bool replaceOthers = false,
    List<AiWriterCodeRow>? writerCodes,
    Future<void>? cut,
    DateTime? cutoffAt,
  }) async {
    final ask = approver;
    if (ask == null) return _Answer.none;
    final prev = _promptTail;
    final gate = Completer<void>();
    _promptTail = gate.future;
    var isCut = false;
    cut?.then((_) => isCut = true);
    try {
      // The request is abandoned while it waits: the question is dropped, never shown.
      await (cut == null ? prev : Future.any<void>([prev, cut.then<void>((_) => throw TimeoutException(null))])).timeout(_remaining(deadline));
    } on TimeoutException {
      // Never got its turn: the next one still waits for the one on screen.
      unawaited(prev.then((_) => gate.complete()));
      return isCut ? _Answer.cut : _Answer.noTime;
    }
    // A request cut off in under a second: a question would only flash up.
    bool tooLate() => cutoffAt != null && cutoffAt.difference(DateTime.now()) < minShown;
    if (isCut || tooLate()) {
      gate.complete();
      return _Answer.cut;
    }
    // Too little time left to be answered: no question is shown.
    if (perWrite && _remaining(deadline) < timings.minQuestion) {
      gate.complete();
      return _Answer.noTime;
    }
    // Name what is reached first (bounded), then work out how long is left.
    final left = _remaining(deadline);
    final reach = await _reach(target, left < timings.reachLookup ? left : timings.reachLookup);
    info.reachName = reach.name;
    final time = _remaining(deadline) < timings.approval ? _remaining(deadline) : timings.approval;
    if (isCut || tooLate()) {
      gate.complete();
      return _Answer.cut;
    }
    if (time == Duration.zero) {
      gate.complete();
      return _Answer.noTime;
    }
    final expired = Completer<void>();
    // The question's own timer ran out (as opposed to an answer or a cut). When
    // the request's deadline, not the question's own limit, set the time, it is
    // the cutoff that ended the question.
    var timedOut = false;
    final limitedByDeadline = _remaining(deadline) < timings.approval;
    final timer = Timer(time, () {
      timedOut = true;
      if (!expired.isCompleted) expired.complete();
    });
    // The request was abandoned while the question is on screen: close it.
    cut?.then((_) {
      if (!expired.isCompleted) expired.complete();
    });
    try {
      info.open = true;
      final answer = await Future.any<bool?>([
        ask(
          AiApprovalRequest(
            app: app,
            write: write,
            label: label.isNotEmpty
                ? label
                : replaceOthers
                ? 'An unnamed steward'
                : 'this connection',
            perWrite: perWrite,
            preview: preview,
            closedApp: closedApp,
            reach: reach.reach,
            reachName: reach.name,
            expired: expired.future,
            settingsChanged: settingsChanged,
            stewardBinder: stewardBinder,
            autoCommitName: autoCommitName,
            autoCommitLevel: autoCommitLevel,
            replaceOthers: replaceOthers,
            writerCodes: writerCodes,
          ),
        ),
        expired.future.then((_) => null),
      ]);
      // A question displayed when the request's cutoff passed.
      if (isCut) return _Answer.cutoffShown;
      if (answer == true) return _Answer.allowed;
      // The dialog closes itself with false when its time is up: that is a
      // miss, not a Deny.
      if (timedOut) return limitedByDeadline ? _Answer.cutoffShown : _Answer.expired;
      return answer == null ? _Answer.none : _Answer.denied;
    } on Object {
      return _Answer.none;
    } finally {
      info.open = false;
      timer.cancel();
      if (!expired.isCompleted) expired.complete();
      gate.complete();
    }
  }

  Future<AiLinkResponse> _write(
    AiLinkWriteBox req,
    AiCode code,
    DateTime deadline,
    bool Function() open,
    _BoxTicket ticket,
  ) async {
    // One question per code: an earlier write of this code is being asked. Read
    // here only to turn a write away at once; whether to ask is read again after
    // the wait.
    final persisted = req.expectRevision != null;
    if (await _askBefore(code, req.box, persisted: persisted) && _askingAhead(ticket)) {
      return AiLinkResponse.error(AiLinkCode.busy);
    }
    // Wait for the writes ahead, up to the deadline.
    final ahead = ticket.prev;
    if (ahead != null && !ahead.done.isCompleted) {
      try {
        await ahead.done.future.timeout(_remaining(deadline));
      } on TimeoutException {
        return AiLinkResponse.error(
          AiLinkCode.busy,
          'Noted is still applying an earlier write to this box.',
        );
      }
    }
    // Nobody is waiting for the answer: nothing else happens.
    if (!open()) return AiLinkResponse.error(AiLinkCode.busy);
    // The setting as it is now, after the wait (0108).
    final ask = await _askBefore(code, req.box, persisted: persisted);
    return host.aiWriteBox(
      req,
      code,
      deadline: deadline,
      recheck: () => _recheck(req.code, code, open),
      onAsked: (asking) => ticket.asking = asking,
      confirm: !ask
          ? null
          : () async {
              // No room or time to ask now: busy (try again), not a refusal.
              if (_remaining(deadline) < timings.minQuestion) return AiLinkCode.busy;
              if (!_canWait(code.id)) return AiLinkCode.busy;
              _enter(code.id);
              try {
                final answer = await _ask(
                  codeId: code.id,
                  writeLength: req.content.length,
                  writeMode: _modeWords(req.mode),
                  app: _appName(req),
                  write: true,
                  label: code.label,
                  target: code.target,
                  perWrite: true,
                  preview: _preview(req),
                  deadline: deadline,
                );
                if (answer == _Answer.noTime) return AiLinkCode.busy;
                if (answer == _Answer.expired || answer == _Answer.cutoffShown) return AiLinkCode.timeout;
                return answer == _Answer.allowed ? null : AiLinkCode.notApproved;
              } finally {
                _leave(code.id);
              }
            },
    );
  }

  // A box, as part of a missed question's key.
  String _boxKey(Object? page, Object? box) => jsonEncode([page, box]);

  // The mode as the missed-approval line words it (never content).
  String _modeWords(AiLinkMode mode) => switch (mode) {
        AiLinkMode.append => 'append',
        AiLinkMode.replaceAi => "replace the AI's part",
        AiLinkMode.replace => 'replace',
      };

  String _preview(AiLinkWriteBox req) {
    final flat = req.content.replaceAll(RegExp(r'\s+'), ' ').trim();
    final short = flat.length > 200 ? '${flat.substring(0, 200)}…' : flat;
    return switch (req.mode) {
      AiLinkMode.append => 'Add: $short',
      AiLinkMode.replaceAi => 'Replace the AI text with: $short',
      AiLinkMode.replace => short.isEmpty ? 'Empty the box' : 'Replace with: $short',
    };
  }

  Future<AiLinkResponse> _access(AiLinkAccess req, AiCode code, DateTime deadline, bool Function() open) async {
    if (!await host.aiWaitLoaded(_remaining(deadline))) return AiLinkResponse.error(AiLinkCode.busy);
    if (code.target.kind == AiCodeTargetKind.box) {
      // An older build's code the box's settings already list (a crash before
      // it was marked moved): the record governs, so a revocation that synced
      // in refuses the read.
      if (!isDocumentCode(code)) {
        final doc = await host.aiLegacyCodeRefusal(code);
        if (doc != null) return AiLinkResponse.error(doc);
      }
      final String? page;
      try {
        page = await host.aiPageOfBox(code.target.id, hint: code.target.page);
      } on AiLookupBusy {
        return AiLinkResponse.error(AiLinkCode.busy);
      }
      if (page == null) return AiLinkResponse.error(AiLinkCode.noBox);
      // A code in the document grants only on its own page (B5).
      if (isDocumentCode(code) && page != code.target.page) return AiLinkResponse.error(AiLinkCode.noBox);
      final refusal = await _recheckAsync(req.code, code, open);
      if (refusal != null) return AiLinkResponse.error(refusal);
      return AiLinkResponse.granted(AiLinkBoxGrant(box: code.target.id, page: page));
    }
    final refusal = _recheck(req.code, code, open);
    if (refusal != null) return AiLinkResponse.error(refusal);
    return AiLinkResponse.granted(AiLinkPagesGrant(pages: host.aiReadablePages(code.target)));
  }

  // The merges this code reaches. The versions were built from the saved page
  // when the user asked; nothing here reads the live editor.
  Future<AiLinkResponse> _mergeRequests(
    AiLinkMergeRequests req,
    AiCode code,
    DateTime deadline,
    bool Function() open,
  ) async {
    if (!await host.aiWaitLoaded(_remaining(deadline))) return AiLinkResponse.error(AiLinkCode.busy);
    final refusal = _recheck(req.code, code, open);
    if (refusal != null) return AiLinkResponse.error(refusal);
    return AiLinkResponse.merges(merges?.pendingFor(code) ?? const []);
  }

  // Takes the AI's merged markdown as a proposal. The user decides.
  Future<AiLinkResponse> _proposeMerge(
    AiLinkProposeMerge req,
    AiCode code,
    DateTime deadline,
    bool Function() open,
  ) async {
    if (!await host.aiWaitLoaded(_remaining(deadline))) return AiLinkResponse.error(AiLinkCode.busy);
    // The code may have been revoked while this waited; nothing awaits between
    // this check and the proposal.
    final refusal = _recheck(req.code, code, open);
    if (refusal != null) return AiLinkResponse.error(refusal);
    final service = merges;
    if (service == null) return AiLinkResponse.error(AiLinkCode.noRequest);
    if (service.pageOf(req.request) case final page? when !grantsFolderStands(req, [host.aiFolderOf(page)])) {
      return AiLinkResponse.error(AiLinkCode.busy);
    }
    return service.propose(code, req.request, req.content);
  }

  // What a question asked, as one line for the missed-approval record: the kind
  // of thing, the box names and the permissions asked, never what would have been
  // written (invariant 3).
  String _askedText({
    required bool perWrite,
    int? writeLength,
    String? writeMode,
    String? reachName,
    String? stewardBinder,
    String? autoCommitName,
    String? replaceIn,
    List<AiWriterCodeRow>? writerCodes,
  }) {
    final String text;
    if (writerCodes != null) {
      // Sorted, so the same boxes asked in another order read the same; each name
      // is already cleaned and cut, so the line as a whole isn't. The permission
      // comes first and a name holds no double quote, so a box's text can't pass
      // for one.
      final boxes = [
        for (final r in writerCodes)
          '(${r.permissionText}${r.closedWrites ? ', also while Noted is closed' : ''}) ${r.box == 'empty' ? 'an empty box' : '"${r.box.replaceAll('"', "'")}"'}',
      ]..sort();
      return 'Writer codes for ${writerCodes.length == 1 ? 'one box' : '${writerCodes.length} boxes'}: ${boxes.join(', ')}';
    } else if (replaceIn != null) {
      // The box by its id: its first line is the text the right is about.
      text = 'may replace text you wrote in box $replaceIn';
    } else if (autoCommitName != null) {
      text = 'confirm settings for ${_cleanField(autoCommitName)}';
    } else if (stewardBinder != null) {
      text = 'Organize in ${_cleanField(stewardBinder)}';
    } else if (perWrite) {
      final name = reachName == null || reachName.isEmpty ? 'a box' : reachName;
      // The mode is part of the line, so it is part of what repeats merge on.
      text = '${writeMode ?? 'write'}, ${writeLength ?? 0} characters, to $name';
    } else {
      text = 'connect';
    }
    return _cleanField(text, ellipsis: true);
  }

  static const Duration _mergeMissedWithin = Duration(minutes: 10);

  // The exact question behind a record of this run, by the record's id, where the
  // line alone doesn't tell (Writer codes, level confirms). Not saved: after a restart it is
  // unknown, and such a record is merged with nothing.
  final Map<String, String> _missedKeys = {};

  // Records a displayed question nobody answered: one `approval_missed` entry
  // in the device-local activity log. A repeat of the same code and question
  // within ten minutes raises the count of the last one instead. Never throws.
  void _recordMissed({required String codeId, required AiCodeTarget target, required String app, required String label, required String asked, String? key}) {
    try {
      final now = DateTime.now().toUtc();
      final prior = service.log.entries().where((e) {
        return e.op == AiActivityOp.approvalMissed &&
            e.code == codeId &&
            e.extra['asked'] == asked &&
            e.extra['dismissed'] != true &&
            e.extra['id'] is String &&
            (key == null || _missedKeys[e.extra['id']] == key) &&
            now.difference(e.time) < _mergeMissedWithin;
      }).lastOrNull;
      if (prior != null) {
        final n = prior.extra['count'];
        service.log.update(
          prior.extra['id']! as String,
          (e) => AiActivityEntry(
            time: now,
            code: e.code,
            target: e.target,
            op: e.op,
            app: e.app,
            label: e.label,
            result: e.result,
            extra: {...e.extra, 'count': (n is int ? n : 1) + 1},
          ),
        );
      } else {
        final r = Random.secure();
        final id = [for (var i = 0; i < 8; i++) r.nextInt(256).toRadixString(16).padLeft(2, '0')].join();
        if (key != null) _missedKeys[id] = key;
        service.log.append(
          AiActivityEntry(
            time: now,
            code: codeId,
            target: target,
            op: AiActivityOp.approvalMissed,
            app: app,
            label: label,
            result: AiLinkCode.timeout.wire,
            extra: {'id': id, 'asked': asked},
          ),
        );
      }
      service.changed();
    } on Object {
      // The record is a convenience; the flash still runs.
    }
  }

  // Logs the request; never throws (the log is a convenience).
  void _log(AiLinkRequest req, AiCode code, String result, {bool duplicate = false}) {
    final op = req is AiLinkAccess ? req.action.wire : (req is AiLinkSteward ? 'steward_${req.stewardOp}' : req.op);
    try {
      service.log.append(
        AiActivityEntry(
          time: DateTime.now().toUtc(),
          code: code.id,
          target: code.target,
          op: op,
          app: _appName(req),
          label: code.label,
          result: result,
          // Nothing was written: the entry had landed before.
          extra: {if (duplicate) 'duplicate': true},
        ),
      );
      service.changed();
    } on Object {
      // Nothing to do.
    }
  }
}
