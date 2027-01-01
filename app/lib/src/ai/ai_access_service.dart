// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:noted_box_ai/noted_box_ai.dart';
import 'package:noted_core/noted_core.dart';

import 'ai_entry_log.dart';

/// A client's app name made fit to show the user: control characters become
/// spaces, format characters (bidi overrides, zero-width) are dropped. An empty
/// name becomes [fallback].
String cleanAiAppName(String? name, {String fallback = 'An AI app'}) {
  final a = name
      ?.replaceAll(RegExp(r'[\p{Cc}  ]', unicode: true), ' ')
      .replaceAll(RegExp(r'\p{Cf}', unicode: true), '')
      .trim();
  return a == null || a.isEmpty ? fallback : a;
}

/// What the app knows of a code an alias holds (0272): only a revoked code's
/// alias is removed or taken without asking.
enum AiAliasCodeState { live, expired, revoked, notFound }

/// A change to the codes failed; [message] is fit to show the user.
class AiAccessException extends AiBoxAccessException {
  const AiAccessException(super.message);
}

/// How a change to a box's settings ended.
enum BoxSettingsSave {
  /// The page file holds it.
  saved,

  /// It was not made, or it was taken back: now and after a restart the
  /// settings are as they were.
  unchanged,

  /// It is in force here and the page isn't saved: Noted keeps trying.
  notYet,

  /// A save gave no answer, or the change could not be taken back.
  unknown,

  /// It was not made: another change that lets more in waits for its save.
  busy,
}

/// What a change tells the user while another one waits for its save.
const String settingsBusyText =
    "Another change to this box isn't saved yet, so this one wasn't made. Try again once it is saved.";

/// The same for a choice between the one in force ([now]) and a wider one
/// ([wider]) that waits: that one is dropped.
String settingsDroppedText(String choice, {required String wider, required String now}) =>
    "$wider wasn't given, and neither was $choice: $now is in force. Choose $choice again once the last change is saved.";

/// What is said of a change that lets more in while its save takes long.
const String settingsLateText =
    "Noted hasn't been able to save the last change to this box yet. It keeps trying.";

/// What a change that is in force and not saved tells the user.
const String settingsNotYetText =
    "This is in force here, but Noted couldn't save the page yet. It keeps trying.";

/// What a change whose save gave no answer tells the user.
const String settingsUnsureText =
    "Noted can't tell whether the page was saved. Check this box's connections and settings before you try again.";

/// What a change to an AI box's codes or settings answers while the app is
/// issuing a Writer code for that box at a steward's request: nothing is
/// changed, and the change can be made again once the issue is over.
const String aiBoxIssuingText = 'Noted is issuing a Writer code for this box. Try again in a moment.';

/// What the service needs from the notebook to keep an AI box's codes and
/// Writer settings in the box's own record (0239): the box on the open page,
/// where the connections panel works.
abstract interface class AiBoxSettingsHost {
  /// The open page's id and the settings of box [boxId] there as stored; null
  /// when the box isn't on the open page or isn't decoded here.
  ({String page, Object? settings})? aiOpenBoxSettings(String boxId);

  /// The box on the open page whose settings list the code [codeId], or null.
  String? aiOpenBoxWithCode(String codeId);

  /// Commits `change(current settings)` as box [boxId]'s settings on the open
  /// page, outside the undo history (`CanvasController.commitBoxSettings`),
  /// and waits for the page to be saved. True only when it was saved. Throws
  /// what [change] throws.
  Future<bool> aiCommitBoxSettings(String boxId, Object? Function(Object? current) change);

  /// As [aiCommitBoxSettings], for a change the user asked for, and says how it
  /// ended. A [withdrawal] (a code revoked, a permission narrowed) is made even
  /// while the page can't be saved, and stays; any other change is taken back
  /// when the save fails, and what changed elsewhere meanwhile stays.
  ///
  /// Only one of those other changes to a box is made at a time, take-back
  /// included; the next is [BoxSettingsSave.busy]. A withdrawal never waits for
  /// it: it is made before this returns, and holds over it. [inForce] runs once the
  /// change is in force, for a withdrawal before this returns; for another change
  /// once it is saved, unless what was withdrawn meanwhile undoes it.
  /// [change] may be applied more than once.
  Future<BoxSettingsSave> aiChangeBoxSettings(
    String boxId,
    Object? Function(Object? current) change, {
    required bool withdrawal,
    void Function()? inForce,
  });

  /// The settings of box [boxId] on the open page without a change that isn't
  /// saved yet and is taken back if it can't be: what a withdrawal is judged by.
  Object? aiSettledBoxSettings(String boxId);

  /// Whether a change to box [boxId] that lets more in has waited long for its
  /// save. The service's listeners are told when that changes.
  bool aiBoxSettingsLate(String boxId);

  /// The settings of box [boxId] in the open page's file, while the page can't be
  /// saved; null when it isn't in trouble. The service's listeners are told when
  /// that changes.
  ({Object? settings})? aiUnsavedBoxFile(String boxId);

  /// Whether the app is issuing a Writer code for a box with this id at a
  /// steward's request (on any page): every change to it answers busy meanwhile.
  bool aiBoxIssuing(String boxId);

  /// What the app knows of the code [codeId] now, for an alias that holds it
  /// (0272): found live, expired or revoked on a page it can read, in the local
  /// store, or not found (its page may not be loaded).
  Future<AiAliasCodeState> aiCodeState(String codeId);
}

/// Shown where the name for a new code would be asked when Noted has no folder
/// for the alias store: it can't find the user's own app data folder on this
/// computer (0272).
const String aliasesUnavailableText =
    "Names for a local AI can't be saved on this computer: Noted can't find the folder to keep them in. Copy the code instead.";

/// Why a code can't be saved under a name of the kind Connect an AI makes for its
/// own Reader codes ([isLocalReaderAlias]).
const String aliasReservedText = 'Noted keeps names like this for itself. Choose another one.';

/// The app's end of the per-box codes, and of the codes on pages and binders
/// (run 2026-11-01-02): the local store `ai-access.json` and the activity log
/// `ai-activity.json`, both in the data folder (beside binders.json and settings.json on desktop).
///
/// It is what an AI box sees ([AiBoxAccess]) and what the settings panel for
/// pages and binders uses ([codesFor], [issue], [activityFor] ...). It reads
/// the files again on every call, so another Noted's change shows at once, and
/// notifies whenever something changes: here, through the link ([changed]),
/// or, with [pollInterval], in the files themselves.
class AiAccessService extends ChangeNotifier implements AiBoxAccess {
  AiAccessService({
    required Directory dataFolder,
    this.pageOfBox,
    Duration? pollInterval,
    Directory? aliasFolder,
    @visibleForTesting AiAliasStore? aliasStore,
    this.aliasNotice,
    @visibleForTesting this.aliasSweepDelay = const Duration(seconds: 1),
    @visibleForTesting this.aliasSweepRetry = const Duration(seconds: 10),
    @visibleForTesting this.aliasSweepTries = 6,
  }) : store = AiAccessStore(_file(dataFolder, aiAccessFileName)),
       log = AiActivityLog(_file(dataFolder, aiActivityFileName)),
       mcpLog = _file(dataFolder, aiMcpLogFileName),
       entries = AiEntryLog(_file(dataFolder, aiEntriesFileName), serverLog: _file(dataFolder, aiMcpLogFileName)),
       aliases = aliasStore ?? (aliasFolder == null ? null : AiAliasStore(aliasFolder)) {
    if (pollInterval != null) startPolling(pollInterval);
  }

  /// Trims the MCP log and the log of entries, prunes revoked codes and starts watching the files every
  /// [interval]. These write `ai-access.json` and the log, so the app calls it
  /// only once it holds the running lock (it is not in the constructor of the
  /// app's own service). Does nothing if it is already polling.
  void startPolling(Duration interval) {
    if (_poll != null || _disposed) return;
    trimMcpLog();
    entries.trim();
    _sweepLocalRevoked();
    pruneRevokedCodes();
    // No alias sweep here: the notebook asks for one once it has loaded, since
    // before that no page can say a code is revoked.
    _stamp = _stampOf();
    _poll = Timer.periodic(interval, (_) => _check());
  }

  static File _file(Directory dir, String name) => File('${dir.path}${Platform.pathSeparator}$name');

  final AiAccessStore store;
  final AiActivityLog log;

  /// The MCP server's access log (`ai-mcp-log.jsonl`): what it did while Noted
  /// wasn't running. The server appends; this service reads it and trims it.
  final File mcpLog;

  /// The log of `entry_id` appends (`ai-entries.jsonl`), by which a retried
  /// append lands once.
  final AiEntryLog entries;

  /// The page a box is on now, to note it on a new box code (informative).
  /// Null: not recorded.
  final Future<String?> Function(String boxId)? pageOfBox;

  /// Where AI boxes keep their codes and Writer settings (0239); the notebook
  /// sets it. Null: everything stays in the local store, as before.
  AiBoxSettingsHost? boxSettingsHost;

  Timer? _poll;
  String _stamp = '';
  bool _disposed = false;

  String _stampOf() {
    final b = StringBuffer();
    for (final f in [store.file, log.file, mcpLog]) {
      try {
        final s = f.statSync();
        b.write('${s.modified.microsecondsSinceEpoch}/${s.size};');
      } on Object {
        b.write('-;');
      }
    }
    return b.toString();
  }

  void _check() {
    final now = _stampOf();
    if (now == _stamp) return;
    trimMcpLog();
    _sweepLocalRevoked();
    _pruneRevoked();
    _stamp = _stampOf();
    changed();
    requestAliasSweep();
  }

  /// Tells the listeners that codes, sessions or the log changed.
  void changed() {
    if (_disposed) return;
    _missedCache = null;
    _aliasView = null;
    if (_poll != null) {
      // An app-side change (a revoke, a log trim) can leave a revoked code
      // with no activity; prune before the stamp is taken, or the next poll
      // sees the same stamp and never does.
      // Only when there is a revoked code, so a plain request doesn't read
      // both logs.
      if (_hasRevoked()) {
        _sweepLocalRevoked();
        _pruneRevoked();
      }
      _stamp = _stampOf();
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _sweepTimer?.cancel();
    _poll?.cancel();
    _poll = null;
    super.dispose();
  }

  List<AiActivityEntry>? _missedCache;

  /// The undismissed `approval_missed` entries of this device's activity log,
  /// oldest first (task 6). Read again after each [changed]; never sent to the
  /// MCP server or shown to an AI.
  List<AiActivityEntry> get missedApprovals => _missedCache ??= [
    for (final e in log.entries())
      if (e.op == AiActivityOp.approvalMissed && e.extra['dismissed'] != true) e,
  ];

  /// Marks the missed-approval entry [id] dismissed (`extra.dismissed`) through
  /// the log's own write path. Nothing else changes. False when it can't be.
  bool dismissMissed(String id) {
    final done = log.update(
      id,
      (e) => AiActivityEntry(
        time: e.time,
        code: e.code,
        target: e.target,
        op: e.op,
        app: e.app,
        label: e.label,
        result: e.result,
        extra: {...e.extra, 'dismissed': true},
      ),
    );
    changed();
    return done;
  }

  // Codes by target ----------------------------------------------------------

  /// The codes of a target (a box, page or binder), including expired ones;
  /// empty if the store can't be read ([problem]).
  List<AiCode> codesFor(AiCodeTargetKind kind, String id) {
    try {
      return [
        for (final c in store.codes())
          if (c.target.kind == kind && c.target.id == id) c,
      ];
    } on AiAccessUnreadable {
      return const [];
    }
  }

  /// Issues a code for [target]. Returns the code text, shown once and never
  /// stored. Throws an [AiAccessException] if the store can't be written.
  Future<String> issue(
    AiCodeTarget target, {
    required AiCodeRole role,
    required String label,
    DateTime? expires,
  }) async {
    final name = label.trim();
    try {
      final issued = store.issue(
        target: target,
        role: role,
        label: name.isEmpty ? 'AI connection' : name,
        expires: expires,
      );
      removeAliasesOf(issued.retired);
      changed();
      return issued.code;
    } on Object catch (e) {
      throw _failure(e);
    }
  }

  /// Renames the code [codeId].
  Future<void> rename(String codeId, String label) async {
    final name = label.trim();
    if (name.isEmpty) return;
    try {
      store.update((d) {
        final c = d.code(codeId);
        if (c != null) d.put(c.copyWith(label: name));
      });
      changed();
    } on Object catch (e) {
      throw _failure(e);
    }
  }

  /// Sets or clears when the code [codeId] expires.
  Future<void> setExpires(String codeId, DateTime? expires) async {
    _guardIssuing(_storeBoxOf(codeId));
    try {
      store.update((d) {
        final c = d.code(codeId);
        if (c != null) d.put(c.withExpires(expires?.toUtc()));
      });
      changed();
    } on Object catch (e) {
      throw _failure(e);
    }
  }

  /// The activity about a target, oldest first: Noted's own log plus what the
  /// MCP server did while Noted was closed (those entries carry
  /// `extra['closed'] == true`). [codes] are the target's codes (by default
  /// those of the local store).
  List<AiActivityEntry> activityFor(AiCodeTargetKind kind, String id, {List<AiCode>? codes}) {
    final known = {for (final c in codes ?? codesFor(kind, id)) c.id: c};
    // An entry of a revoked code stays, marked (`extra['revoked']`).
    AiActivityEntry mark(AiActivityEntry e) => known[e.code]?.isRevoked ?? false
        ? AiActivityEntry(
            time: e.time,
            code: e.code,
            target: e.target,
            op: e.op,
            app: e.app,
            label: e.label,
            result: e.result,
            extra: {...e.extra, 'revoked': true},
          )
        : e;
    final own = [for (final e in log.entriesFor(kind, id)) mark(e)];
    final closed = [
      for (final e in mcpLogEntries())
        // Only entries of a code that exists for this target: the file is
        // appended to by another process, so a stray line shows nothing.
        // A `write_entry` line is the log of entries', not a request.
        if (e.op != aiEntryLogOp && e.target.kind == kind && e.target.id == id && known[e.code] != null)
          AiActivityEntry(
            time: e.time,
            code: e.code,
            target: e.target,
            op: e.op,
            app: e.app.isEmpty ? '' : cleanAiAppName(e.app),
            // The code's name now, not the one the server saw.
            label: known[e.code]!.label,
            result: e.result,
            extra: {'closed': true, if (known[e.code]!.isRevoked) 'revoked': true},
          ),
    ];
    if (closed.isEmpty) return own;
    // A stable merge by time: on a tie Noted's own entry comes first.
    final all = [...own, ...closed];
    final order = {for (var i = 0; i < all.length; i++) all[i]: i};
    return all..sort((a, b) {
      final c = a.time.compareTo(b.time);
      return c != 0 ? c : order[a]!.compareTo(order[b]!);
    });
  }

  /// When the user last answered (Allow or Deny) a question about [code] that
  /// was asked at startup for a request made while Noted was closed; null if
  /// never. Kept on the code record as `pendingAnswered`.
  static DateTime? pendingAnswered(AiCode code) {
    final v = code.extra['pendingAnswered'];
    return v is String ? DateTime.tryParse(v)?.toUtc() : null;
  }

  /// Notes that the user answered the startup question about [codeId] at
  /// [at]. Throws what the store throws.
  void markPendingAnswered(String codeId, DateTime at) => store.update((d) {
    final c = d.code(codeId);
    if (c == null) return;
    d.put(
      AiCode(
        id: c.id,
        target: c.target,
        roleName: c.roleName,
        label: c.label,
        hash: c.hash,
        created: c.created,
        lastUsed: c.lastUsed,
        expires: c.expires,
        approved: c.approved,
        revoked: c.revoked,
        sessions: c.sessions,
        extra: {...c.extra, 'pendingAnswered': at.toUtc().toIso8601String()},
        rawTimes: c.rawTimes,
      ),
    );
  });

  /// The entries of the MCP server's log, in file order. Empty if the file is
  /// missing or can't be read.
  List<AiMcpLogEntry> mcpLogEntries() {
    try {
      // As bytes, decoded leniently: a multi-byte character cut by a crash
      // mid-write must not hide the other entries.
      return parseAiMcpLog(utf8.decode(mcpLog.readAsBytesSync(), allowMalformed: true));
    } on Object {
      return const [];
    }
  }

  /// Keeps the last [keep] lines of the MCP server's log once it holds more,
  /// and every `write_entry` line before them that still counts
  /// ([aiEntryWindow]), and every receipt of a filing that does
  /// ([inboxReceiptLinesToKeep]): without them a retry could land again.
  /// The file is rewritten in place under a lock on the file itself, so a
  /// server appending at the same moment waits instead of being lost; a line
  /// it was in the middle of writing is kept. A file that can't be opened or
  /// read is not touched. Returns whether it trimmed.
  bool trimMcpLog({int keep = aiActivityMaxEntries}) {
    RandomAccessFile? raf;
    try {
      if (!mcpLog.existsSync()) return false;
      raf = mcpLog.openSync(mode: FileMode.append);
      // A short wait for the lock; if another process keeps it, leave the
      // file as it is (the next change tries again).
      final until = DateTime.now().add(const Duration(milliseconds: 500));
      while (true) {
        try {
          raf.lockSync(FileLock.exclusive);
          break;
        } on FileSystemException {
          if (DateTime.now().isAfter(until)) return false;
          sleep(const Duration(milliseconds: 20));
        }
      }
      try {
        final length = raf.lengthSync();
        raf.setPositionSync(0);
        final bytes = raf.readSync(length);
        if (bytes.length != length) return false;
        // Line ends; a last line without one is a line being written.
        final ends = <int>[
          for (var i = 0; i < bytes.length; i++)
            if (bytes[i] == 0x0A) i,
        ];
        final lines = ends.length + (bytes.isNotEmpty && bytes.last != 0x0A ? 1 : 0);
        if (lines <= keep) return false;
        final from = ends[lines - keep - 1] + 1;
        final now = entries.now;
        // Every line, those that stay anyway too: a later receipt of an entry
        // replaces an earlier one.
        final texts = <String>[];
        var start = 0;
        for (final end in ends) {
          texts.add(utf8.decode(bytes.sublist(start, end), allowMalformed: true));
          start = end + 1;
        }
        final receipts = inboxReceiptLinesToKeep(texts, now);
        final tail = BytesBuilder();
        start = 0;
        for (final (i, end) in ends.indexed) {
          if (end >= from) break;
          final line = bytes.sublist(start, end + 1);
          start = end + 1;
          final counts = isInboxReceiptLine(texts[i])
              ? receipts.contains(i)
              : parseAiEntryRow(texts[i])?.inWindow(now) ?? false;
          if (counts) tail.add(line);
        }
        if (tail.length == from) return false;
        tail.add(bytes.sublist(from));
        // Opened with FileMode.append, the file is still read-write: the kept
        // lines are written over its start and only then is it shortened. A
        // crash part way leaves the kept lines whole (at worst repeated, with
        // one broken line at the seam, which the parser skips); nothing is
        // lost.
        try {
          raf.setPositionSync(0);
          raf.writeFromSync(tail.toBytes());
          raf.flushSync();
          raf.truncateSync(tail.length);
          raf.flushSync();
        } on Object {
          return false;
        }
        return true;
      } finally {
        raf.unlockSync();
      }
    } on Object {
      return false;
    } finally {
      try {
        raf?.closeSync();
      } on Object {
        // Nothing to do.
      }
    }
  }

  // The text of a log file for the prune check: '' if it is missing, null if
  // it exists but can't be read (then nothing is pruned).
  String? _rawLog(File f) {
    try {
      return utf8.decode(f.readAsBytesSync(), allowMalformed: true);
    } on Object {
      return FileSystemEntity.typeSync(f.path) == FileSystemEntityType.notFound ? '' : null;
    }
  }

  /// Removes the records of revoked codes with no activity left in either log
  /// (Noted's `ai-activity.json` and the MCP server's `ai-mcp-log.jsonl`),
  /// so `ai-access.json` doesn't grow with every revoke. A code that isn't
  /// revoked, or has any entry left, stays. The check is on the raw log text
  /// (the code id appearing anywhere), so a line this build can't parse keeps
  /// its code. A log that can't be read, or a store that can't be read or
  /// written, prunes nothing. Returns the number removed.
  int pruneRevokedCodes() {
    final removed = _pruneRevoked();
    if (removed > 0) changed();
    return removed;
  }

  bool _hasRevoked() {
    try {
      return store.codes().any((c) => c.isRevoked);
    } on Object {
      return false;
    }
  }

  // The MCP log's text read under the same lock the server's append and
  // [trimMcpLog] use; the lock is held until [release]. '' if the file is
  // missing; null if it can't be locked or read (then nothing is pruned).
  ({String? text, void Function() release}) _lockedMcpLog() {
    RandomAccessFile? raf;
    void release() {
      try {
        raf?.unlockSync();
      } on Object {
        // Nothing to do.
      }
      try {
        raf?.closeSync();
      } on Object {
        // Nothing to do.
      }
      raf = null;
    }

    try {
      if (!mcpLog.existsSync()) return (text: '', release: release);
      raf = mcpLog.openSync(mode: FileMode.append);
      final until = DateTime.now().add(const Duration(milliseconds: 500));
      while (true) {
        try {
          raf!.lockSync(FileLock.exclusive);
          break;
        } on FileSystemException {
          if (DateTime.now().isAfter(until)) {
            release();
            return (text: null, release: release);
          }
          sleep(const Duration(milliseconds: 20));
        }
      }
      final length = raf!.lengthSync();
      raf!.setPositionSync(0);
      final bytes = raf!.readSync(length);
      if (bytes.length != length) {
        release();
        return (text: null, release: release);
      }
      return (text: utf8.decode(bytes, allowMalformed: true), release: release);
    } on Object {
      release();
      return (text: null, release: release);
    }
  }

  // The ids of the codes any alias holds.
  Set<String> _aliasedCodeIds() {
    final s = aliases;
    if (s == null) return const {};
    return {
      for (final a in s.read().aliases)
        if (a.codeId != null) a.codeId!,
    };
  }

  int _pruneRevoked() {
    try {
      // Look first, so the file isn't rewritten when there is nothing to do.
      final own0 = _rawLog(log.file);
      final closed0 = _rawLog(mcpLog);
      if (own0 == null || closed0 == null) return 0;
      // A store that can't be read, or none at all (no alias folder), may name
      // any revoked record: nothing is pruned.
      final store0 = aliases;
      if (store0 == null || !store0.read().usable) return 0;
      // A revoked record an alias still names isn't pruned (0272).
      final named = _aliasedCodeIds();
      if (!store.codes().any((c) => c.isRevoked && !named.contains(c.id) && !own0.contains(c.id) && !closed0.contains(c.id))) return 0;
      var removed = 0;
      store.update((d) {
        final revoked = [
          for (final c in d.codes)
            if (c.isRevoked) c,
        ];
        if (revoked.isEmpty) return;
        // The MCP log is locked from the read to the end of the removal, so an
        // append the server makes in that span waits and is seen. A request the
        // server checked against the store before the revoke can still append
        // after the prune; closing that would need the server to take the
        // store lock.
        final locked = _lockedMcpLog();
        try {
          final own = _rawLog(log.file);
          final closed = locked.text;
          if (own == null || closed == null) return;
          for (final c in revoked) {
            if (!named.contains(c.id) && !own.contains(c.id) && !closed.contains(c.id) && d.remove(c.id)) removed++;
          }
        } finally {
          locked.release();
        }
      });
      return removed;
    } on Object {
      return 0;
    }
  }

  AiAccessException _failure(Object e) {
    if (e is AiAccessException) return e;
    if (e is AiAccessUnreadable) {
      return const AiAccessException(
        "Noted can't read its AI codes file, so nothing was changed. The file is kept as it is.",
      );
    }
    if (e is FileLockTimeout) {
      return const AiAccessException('The AI codes are busy. Try again in a moment.');
    }
    if (e is ArgumentError) return AiAccessException('${e.message}');
    return const AiAccessException("Noted couldn't save the AI codes. Check that its data folder can be written to.");
  }

  // Aliases (0272) -----------------------------------------------------------

  /// The alias store, or null when this app has no folder for one (a test that
  /// passes none; never the real folder by default).
  final AiAliasStore? aliases;

  /// Why a change to the alias store didn't happen, for the user.
  static String aliasFailureText(AiAliasSave s) => switch (s) {
    AiAliasSave.saved => '',
    AiAliasSave.taken => 'The name was taken meanwhile. Nothing was saved.',
    AiAliasSave.kept => "That name holds an entry Noted can't read, which was kept as it is. Choose another name.",
    AiAliasSave.busy => 'The alias file is in use. Nothing was saved: try again in a moment.',
    AiAliasSave.unreadable =>
      "Noted can't read its alias file (it is damaged or from a newer Noted), so nothing was saved. The file is kept as it is.",
    AiAliasSave.notRestricted =>
      "Noted couldn't limit the alias file to your account, so nothing was saved.",
    AiAliasSave.failed => "Noted couldn't save the alias.",
  };

  @override
  List<String> aliasNames(String codeId) {
    final s = aliases;
    if (s == null) return const [];
    // Read once after each change, not on every build of every row. A read
    // that fails for now (the file is held by another program) shows the last
    // good list and is tried again the next time the names are asked for.
    var view = _aliasView;
    if (view == null) {
      try {
        view = _aliasView = _lastGoodAliasView = s.readOnce();
      } on FileSystemException {
        view = _lastGoodAliasView;
      }
    }
    return view?.namesOf(codeId) ?? const [];
  }

  AiAliasFile? _aliasView;
  AiAliasFile? _lastGoodAliasView;

  @override
  Future<String?> removeAlias(String name, String codeId) async {
    final s = aliases;
    if (s == null) return null;
    final r = s.removeName(name, codeId: codeId);
    changed();
    return r == AiAliasSave.saved ? null : aliasFailureText(r);
  }

  /// What the app knows of the code [codeId]: through the host (the pages it
  /// can read), else the local store. A page that can't be read now leaves the
  /// code live: it is never removed because it was merely not found.
  Future<AiAliasCodeState> aliasCodeState(String codeId) async => await _aliasStateOrNull(codeId) ?? AiAliasCodeState.live;

  // The state, or null when it can't be told now (a page or the store can't be
  // read): the caller treats that as live, and a sweep as not done.
  Future<AiAliasCodeState?> _aliasStateOrNull(String codeId) async {
    final host = boxSettingsHost;
    if (host != null) {
      try {
        final s = await host.aiCodeState(codeId);
        if (s != AiAliasCodeState.notFound) return s;
      } on Object {
        return null;
      }
    }
    try {
      final c = store.read().code(codeId);
      if (c == null) return AiAliasCodeState.notFound;
      if (c.isRevoked) return AiAliasCodeState.revoked;
      return c.isExpired(DateTime.now()) ? AiAliasCodeState.expired : AiAliasCodeState.live;
    } on Object {
      return null;
    }
  }

  /// Shown with the offer when the alias folder is not the real one the AI server
  /// reads (a scratch run); null otherwise.
  final String? aliasNotice;

  /// How long a requested alias sweep waits, how long before a retry, and how
  /// many tries a request gets (see [requestAliasSweep]).
  final Duration aliasSweepDelay;
  final Duration aliasSweepRetry;
  final int aliasSweepTries;


  @override
  AiAliasOffer? aliasOffer(String code) {
    final s = aliases;
    if (parseAiToken(code) == null) return null;
    if (s == null) return const AiAliasOffer.unavailable(aliasesUnavailableText);

    return AiAliasOffer(
      notice: aliasNotice,
      check: (name) async {
        final clean = cleanAiAliasName(name);
        final id = clean == null ? null : s.read().named(clean)?.codeId;
        if (id == null) return null;
        // Looked up before the lock: it can mean reading pages.
        final state = await aliasCodeState(id);
        return AiAliasHolder(codeId: id, revoked: state == AiAliasCodeState.revoked);
      },
      save: (name, seen) async {
        if (isLocalReaderAlias(cleanAiAliasName(name) ?? '')) return const AiAliasOutcome.failed(aliasReservedText);
        // Under the lock the save only compares: the name is free, or still holds
        // the code id seen here.
        final r = s.save(name, code, replacesCodeId: seen?.codeId);
        changed();
        return r == AiAliasSave.saved ? const AiAliasOutcome.saved() : AiAliasOutcome.failed(aliasFailureText(r));
      },
    );
  }

  /// Removes the aliases of the codes [codeIds], by code id and never by name.
  /// Called after the codes were revoked or retired. Returns the names removed.
  List<String> removeAliasesOf(Iterable<String> codeIds) {
    final s = aliases;
    final ids = codeIds.toSet();
    if (s == null) return const [];
    try {
      final r = s.removeByCodeIds(ids);
      if (r.names.isNotEmpty) changed();
      return r.names;
    } on Object {
      // The sweep removes them later; a revoked code is refused meanwhile.
      return const [];
    }
  }

  // The revoked codes of the local store that an alias holds: removed before
  // the prune, which would otherwise drop the record the alias still names. It
  // also deletes a leftover temporary file of the alias store.
  void _sweepLocalRevoked() {
    final s = aliases;
    if (s == null) return;
    try {
      removeAliasesOf([
        for (final c in store.codes())
          if (c.isRevoked) c.id,
      ]);
    } on Object {
      // An unreadable store has nothing known to be revoked.
    }
  }

  /// Asks for a sweep soon (0272), after the notebook has loaded and after a
  /// change to the documents that can revoke or retire a code (a page or binder
  /// file from a sync, a watcher or a folder check, a merge). Calls within
  /// [aliasSweepDelay] make one sweep. A sweep that was not done (a page or the
  /// store couldn't be read, a removal didn't land) is tried again after
  /// [aliasSweepRetry], up to [aliasSweepTries] times.
  void requestAliasSweep({bool fresh = false}) {
    if (fresh) {
      _noPage.clear();
      _noPageGeneration++;
    }
    if (_disposed || aliases == null) return;
    // One sweep at a time: a request while one runs makes one more after it.
    if (_sweepsRunning > 0) {
      _sweepAgain = true;
      return;
    }
    _sweepTimer ??= Timer(aliasSweepDelay, _runRequestedSweep);
  }

  /// Whether a requested sweep is waiting (for tests).
  @visibleForTesting
  bool get aliasSweepPending => _sweepTimer?.isActive ?? false;

  /// How many requested sweeps have run (for tests).
  @visibleForTesting
  int aliasSweepRuns = 0;

  // Codes found on no page at a sweep: not looked for again, page by page, until
  // the next load or a change to the documents (a [requestAliasSweep] with
  // `fresh`), so a burst of sweeps doesn't read every page each time.
  final Set<String> _noPage = {};
  // Bumped whenever [_noPage] is cleared: a sweep that read its pages before a
  // change to the documents must not add what it found to the new cache.
  int _noPageGeneration = 0;

  Timer? _sweepTimer;
  int _sweepAttempts = 0;

  /// Whether a requested sweep is running now (for tests).
  @visibleForTesting
  bool get aliasSweepRunning => _sweepsRunning > 0;
  int _sweepsRunning = 0;
  bool _sweepAgain = false;

  Future<void> _runRequestedSweep() async {
    _sweepTimer = null;
    if (_disposed) return;
    aliasSweepRuns++;
    _sweepsRunning++;
    final bool done;
    try {
      done = await sweepAliases();
    } finally {
      _sweepsRunning--;
    }
    if (_disposed) return;
    if (_sweepAgain) {
      _sweepAgain = false;
      _sweepTimer ??= Timer(aliasSweepDelay, _runRequestedSweep);
      return;
    }
    if (done) {
      _sweepAttempts = 0;
    } else if (++_sweepAttempts < aliasSweepTries) {
      _sweepTimer ??= Timer(aliasSweepRetry, _runRequestedSweep);
    } else {
      _sweepAttempts = 0; // the next request starts again
    }
  }

  /// Removes the aliases whose code the app knows to be revoked, and always the
  /// store's leftover temporary files (under the lock, even when no alias goes). An alias is
  /// never removed because its code is merely not found or expired. True when
  /// every alias could be looked at and every removal landed; false asks for
  /// another try.
  Future<bool> sweepAliases() async {
    final s = aliases;
    if (s == null || _disposed) return true;
    try {
      final file = s.read();
      if (!file.usable) return false;
      final generation = _noPageGeneration;
      final revoked = <String>{};
      var complete = true;
      for (final a in file.aliases) {
        final id = a.codeId;
        if (id == null) continue;
        if (_noPage.contains(id)) continue;
        final state = await _aliasStateOrNull(id);
        if (state == null) {
          complete = false;
        } else if (state == AiAliasCodeState.notFound) {
          if (generation == _noPageGeneration) _noPage.add(id);
        } else if (state == AiAliasCodeState.revoked) {
          revoked.add(id);
        }
      }
      if (_disposed) return true;
      // Always: it also takes the lock and removes the store's leftover temporary
      // files, which hold every code, even when no alias is removed.
      removeAliasesOf(revoked);
      final left = s.read();
      return complete && left.usable && !left.aliases.any((a) => a.codeId != null && revoked.contains(a.codeId));
    } on Object {
      return false;
    }
  }

  // AiBoxAccess --------------------------------------------------------------

  // The box's codes and Writer settings in its record, when the box is on the
  // open page: the open page's id, and `settings.access` (null when the box
  // has none yet). Null when there is no host or the box isn't open.
  ({String page, Object? settings, AiAccessSettings? access})? _open(String boxId) {
    final o = boxSettingsHost?.aiOpenBoxSettings(boxId);
    if (o == null) return null;
    return (page: o.page, settings: o.settings, access: BoxSettings.read(o.settings)?.access);
  }

  // The older build's codes of the box that still count (not moved into the
  // box's settings).
  List<AiCode> _legacyCodes(String boxId) => [
    for (final c in codesFor(AiCodeTargetKind.box, boxId))
      if (!isMovedToDocument(c)) c,
  ];

  /// The box's codes: those in its record (0239), with this machine's approval
  /// and last use, and an older build's codes not merged into it yet. A code
  /// whose record is a copy (another box or page id) is marked
  /// [aiCodeCopiedKey]: it is inert there.
  @override
  List<AiCode> connections(String boxId) {
    final legacy = _legacyCodes(boxId);
    final open = _open(boxId);
    final access = open?.access;
    if (open == null || access == null) return legacy;
    AiAccessDoc? doc;
    try {
      doc = store.read();
    } on AiAccessUnreadable {
      doc = null;
    }
    final revoked = access.revoked;
    return [
      ...legacy.where((c) => access.code(c.id) == null),
      for (final c in access.codes)
        c.toAiCode(
          local: doc?.localRow(c.id),
          revoked: revoked.contains(c.id),
          copied: !c.boundTo(box: boxId, page: open.page),
        ),
    ];
  }

  // Throws when a Writer code is being issued for box [boxId] (null: no box).
  void _guardIssuing(String? boxId) {
    if (boxId != null && (boxSettingsHost?.aiBoxIssuing(boxId) ?? false)) throw const AiAccessException(aiBoxIssuingText);
  }

  // The box the local store's code [codeId] is for, or null.
  String? _storeBoxOf(String codeId) {
    try {
      final c = store.read().code(codeId);
      return c != null && c.target.kind == AiCodeTargetKind.box ? c.target.id : null;
    } on Object {
      return null;
    }
  }

  // A settings object this build can't change.
  static const AiAccessException _newerSettings = AiAccessException(
    'This box was set up by a newer version of Noted, so its connections can\'t be changed here.',
  );

  static const AiAccessException _notSaved = AiAccessException(
    "Noted couldn't save the page, so nothing was changed.",
  );

  static const AiAccessException _notYet = AiAccessException(settingsNotYetText);

  static const AiAccessException _unsure = AiAccessException(settingsUnsureText);

  // Nobody has the code of a connection made here: it was never shown.
  static const AiAccessException _connectUnsure = AiAccessException(
    "Noted can't tell whether the page was saved, so no code is shown. If a new connection is listed, revoke it "
    'and connect again. The old Writer connection may no longer work.',
  );

  static const AiAccessException _notRevokedHere = AiAccessException(
    "This code's page isn't open, so Noted couldn't revoke it from here. Open its page and revoke the code there.",
  );

  // A code that lives in its box's settings, which can't be read here.
  static const AiAccessException _settingsUnread = AiAccessException(
    "Noted can't read this box's connections now, so nothing was changed. Open its page and try again.",
  );
  @override
  String? waiting(String boxId) => boxSettingsHost?.aiBoxSettingsLate(boxId) ?? false ? settingsLateText : null;

  @override
  AiUnsavedSettings unsaved(String boxId) {
    final host = boxSettingsHost;
    final shown = _open(boxId)?.access;
    if (host == null || shown == null) return aiAllSaved;
    AiAccessSettings of(Object? settings) => BoxSettings.read(settings)?.access ?? const AiAccessSettings({});
    final settled = of(host.aiSettledBoxSettings(boxId));
    final file = host.aiUnsavedBoxFile(boxId);
    final late = host.aiBoxSettingsLate(boxId);
    AiUnsaved? stands(Object Function(AiAccessSettings s) value) {
      if (value(shown) != value(settled)) return late ? AiUnsaved.waiting : AiUnsaved.saving;
      return file != null && value(shown) != value(of(file.settings)) ? AiUnsaved.inForceHere : null;
    }

    return (
      permission: stands((s) => s.writerPermission),
      ask: stands((s) => s.askBeforeWrite),
      closed: stands((s) => s.closedWrites),
      codes: {for (final c in shown.codes) c.id}.difference({for (final c in settled.codes) c.id}),
    );
  }

  /// Issues a code for [boxId]: the code, with the key's hash only, goes into
  /// the box's settings (0239) through an outside-undo commit, and the code is
  /// returned only once that is saved; a save that fails takes all of it back.
  /// A new Writer retires the box's other live Writers (tombstones). Without a host the code goes to the local
  /// store, as before.
  @override
  Future<String> connect(
    String boxId, {
    required AiCodeRole role,
    required String label,
    DateTime? expires,
  }) async {
    _guardIssuing(boxId);
    final host = boxSettingsHost;
    final open = _open(boxId);
    if (host == null || open == null) {
      // No box record to keep it in (no host, or the box isn't an AI box on
      // the open page): the local store, as before; the box takes it in when
      // its page is next opened.
      String? page;
      try {
        page = await pageOfBox?.call(boxId);
      } on Object {
        page = null;
      }
      return issue(AiCodeTarget.box(boxId, page: page), role: role, label: label, expires: expires);
    }
    if (open.settings != null && !isKnownBoxSettings(open.settings)) throw _newerSettings;
    final name = label.trim().isEmpty ? 'AI connection' : label.trim();
    final token = newAiToken();
    final entry = BoxSettingsCode.entry(
      id: token.id,
      role: role,
      label: name,
      hash: token.hash,
      created: DateTime.now(),
      expires: expires,
      box: boxId,
      page: open.page,
    );
    final legacyWriters = [
      if (role == AiCodeRole.writer)
        for (final c in _legacyCodes(boxId))
          if (!c.isRevoked && c.role == AiCodeRole.writer) c.id,
    ];
    final BoxSettingsSave save;
    var retiredNow = <String>[];
    try {
      save = await host.aiChangeBoxSettings(boxId, withdrawal: false, (current) {
        final access = BoxSettings.read(current)?.access;
        final retired = retiredNow = [
          if (role == AiCodeRole.writer && access != null)
            for (final c in access.codes)
              if (c.role == AiCodeRole.writer && !access.revoked.contains(c.id)) c.id,
          ...legacyWriters,
        ];
        final next = boxSettingsAddCode(current, entry);
        return retired.isEmpty ? next : boxSettingsRevoke(next, retired);
      });
    } on StateError {
      throw _newerSettings;
    }
    if (save == BoxSettingsSave.busy) throw const AiAccessException(settingsBusyText);
    if (save == BoxSettingsSave.unknown) throw _connectUnsure;
    if (save != BoxSettingsSave.saved) throw _notSaved;
    // The code that was retired loses its aliases, by code id (0272): the revoke
    // is saved first.
    removeAliasesOf(retiredNow);
    // The older build's Writers are retired in the store too.
    for (final id in legacyWriters) {
      try {
        store.revoke(id);
      } on Object {
        // Its tombstone in the box (set in the same commit) refuses it where the
        // box is read, listed there or not; the store row is only brought in line.
      }
    }
    changed();
    return token.token;
  }

  /// Revokes the code [codeId]. A code in a box's settings: the tombstone is
  /// committed and saved first, then this machine's row is dropped (a crash in
  /// between leaves a revoked code with a stale row, which is refused). While
  /// the page can't be saved the tombstone stays on screen and the row goes at
  /// once, so the page file alone grants nothing here. A code that moved into its
  /// box is refused while the box's settings can't be read: revoked here alone, it
  /// would stay live there without its alias.
  @override
  Future<void> revoke(String codeId) async {
    final host = boxSettingsHost;
    final boxId = host?.aiOpenBoxWithCode(codeId);
    _guardIssuing(boxId ?? _storeBoxOf(codeId));
    if (host != null && boxId != null) {
      final BoxSettingsSave save;
      try {
        save = await host.aiChangeBoxSettings(
          boxId,
          withdrawal: true,
          inForce: () {
            try {
              store.dropLocal(codeId);
            } on Object {
              // The tombstone refuses it already.
            }
            changed();
          },
          (current) => boxSettingsRevoke(current, [codeId]),
        );
      } on StateError {
        throw _newerSettings;
      }
      if (save == BoxSettingsSave.unchanged) throw _notSaved;
      // An alias goes once the revoke is saved (0272).
      if (save == BoxSettingsSave.saved) removeAliasesOf([codeId]);
      changed();
      if (save == BoxSettingsSave.notYet) throw _notYet;
      if (save == BoxSettingsSave.unknown) throw _unsure;
      return;
    }
    try {
      final row = store.read().code(codeId);
      if (row != null && !row.isRevoked && isMovedToDocument(row)) {
        final open = host?.aiOpenBoxSettings(row.target.id);
        if (open == null || (open.settings != null && !isKnownBoxSettings(open.settings))) throw _settingsUnread;
      }
      store.revoke(codeId);
      // Only a code the local store now holds as revoked loses its aliases: a code
      // that lives in a page that isn't open is still live, and the alias is
      // the only copy of it.
      if (store.read().code(codeId)?.isRevoked != true) throw _notRevokedHere;
      removeAliasesOf([codeId]);
      changed();
    } on Object catch (e) {
      throw _failure(e);
    }
  }

  // Sets the access scalar [key] of [boxId] to [value] in the box's settings,
  // and records that this machine's user chose it: the box's approved codes
  // count as approved under the new value of that setting (B8: only a change
  // from another computer asks again). A [withdrawal] narrows what the box
  // allows. False: the box isn't open here, so the older store is used.
  Future<bool> _setInDocument(String boxId, String key, Object? value, AiGrantedUnder Function(AiGrantedUnder g, AiAccessSettings now) consent, {required bool withdrawal}) async {
    _guardIssuing(boxId);
    final host = boxSettingsHost;
    final open = _open(boxId);
    if (host == null || open == null) return false;
    if (open.settings != null && !isKnownBoxSettings(open.settings)) throw _newerSettings;
    void approve() {
      final now = _open(boxId)?.access;
      if (now == null) return;
      try {
        final doc = store.read();
        for (final c in now.codes) {
          final row = doc.localRow(c.id);
          if (row == null || !row.isApproved) continue;
          store.setGrantedUnder(c.id, consent(row.grantedUnder ?? AiGrantedUnder.narrowest, now));
        }
      } on Object {
        // The next write asks again: the safe side.
      }
    }

    final BoxSettingsSave save;
    try {
      save = await host.aiChangeBoxSettings(
        boxId,
        withdrawal: withdrawal,
        inForce: () {
          approve();
          changed();
        },
        (current) => boxSettingsSetAccess(current, key, value),
      );
    } on StateError {
      throw _newerSettings;
    }
    switch (save) {
      case BoxSettingsSave.saved:
        changed();
        return true;
      case BoxSettingsSave.unchanged:
        throw _notSaved;
      case BoxSettingsSave.notYet:
        throw _notYet;
      case BoxSettingsSave.unknown:
        throw _unsure;
      case BoxSettingsSave.busy:
        throw const AiAccessException(settingsBusyText);
    }
  }

  @override
  Future<void> revokeSession(String codeId, String sessionId) async {
    try {
      store.removeSession(codeId, sessionId);
      changed();
    } on Object catch (e) {
      throw _failure(e);
    }
  }

  // The box's Writer settings from its record when it has them there, else
  // from the older store.
  @override
  bool askBeforeWrite(String boxId) => _open(boxId)?.access?.askBeforeWrite ?? store.askBeforeWrite(boxId);

  @override
  Future<void> setAskBeforeWrite(String boxId, bool value) async {
    if (await _setInDocument(
      boxId,
      'askBeforeWrite',
      value,
      (g, now) => AiGrantedUnder(writerPermission: g.writerPermission, closedWrites: g.closedWrites, askBeforeWrite: value),
      withdrawal: value,
    )) {
      return;
    }
    try {
      store.setAskBeforeWrite(boxId, value);
      changed();
    } on Object catch (e) {
      throw _failure(e);
    }
  }

  @override
  AiWriterPermission writerPermission(String boxId) =>
      _open(boxId)?.access?.writerPermission ?? store.writerPermission(boxId);

  @override
  Future<void> setWriterPermission(String boxId, AiWriterPermission value) async {
    Future<bool> set(AiWriterPermission value, {required bool withdrawal}) => _setInDocument(
      boxId,
      'writerPermission',
      value.wire,
      (g, now) => AiGrantedUnder(writerPermission: value, closedWrites: g.closedWrites, askBeforeWrite: g.askBeforeWrite),
      withdrawal: withdrawal,
    );
    final settled = BoxSettings.read(boxSettingsHost?.aiSettledBoxSettings(boxId))?.access?.writerPermission ?? AiWriterPermission.append;
    final narrows = value.index <= settled.index;
    // Between the settled value and a wider one that isn't saved yet: the wider
    // one goes now, and [value] is a change like any other (so not made yet).
    final wider = writerPermission(boxId);
    final drops = !narrows && value.index < wider.index;
    if (drops) set(settled, withdrawal: true).ignore();
    try {
      if (await set(value, withdrawal: narrows)) return;
    } on AiAccessException catch (e) {
      if (!drops || e.message != settingsBusyText) rethrow;
      String name(AiWriterPermission p) => aiPermissionText(p).$1;
      throw AiAccessException(settingsDroppedText(name(value), wider: name(wider), now: name(settled)));
    }
    try {
      store.setWriterPermission(boxId, value);
      changed();
    } on Object catch (e) {
      throw _failure(e);
    }
  }

  @override
  bool closedWrites(String boxId) => _open(boxId)?.access?.closedWrites ?? store.closedWrites(boxId);

  @override
  Future<void> setClosedWrites(String boxId, bool value) async {
    if (await _setInDocument(
      boxId,
      'closedWrites',
      value,
      (g, now) => AiGrantedUnder(writerPermission: g.writerPermission, closedWrites: value, askBeforeWrite: g.askBeforeWrite),
      withdrawal: !value,
    )) {
      return;
    }
    try {
      store.setClosedWrites(boxId, value);
      changed();
    } on Object catch (e) {
      throw _failure(e);
    }
  }

  @override
  List<AiActivityEntry> activity(String boxId) =>
      activityFor(AiCodeTargetKind.box, boxId, codes: connections(boxId));

  @override
  String? get problem {
    try {
      store.read();
      return null;
    } on AiAccessUnreadable {
      return "Noted can't read its AI codes file. No code works until it is fixed or removed.";
    }
  }
}
