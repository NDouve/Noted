// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/noted_core_read.dart' show InboxFile, InboxFileProblem, inboxFormatVersion, inboxNewFileBytes;
import 'package:noted_mcp/noted_mcp.dart';
import 'package:noted_sync/noted_sync.dart';

/// The receipts of the filings, which outlast a restart.
abstract interface class InboxReceipts {
  /// The one of the connection's [entryId].
  InboxReceipt? of(String connectionId, String entryId);

  /// Every other one, of every connection.
  Iterable<InboxReceipt> others(String connectionId, String entryId);

  /// Keeps [receipt]; it is on the disk when this returns. Throws when it can't be
  /// kept. A connection that is gone has no receipts: a first write for it can't
  /// be kept, and what became of an earlier one needn't be.
  void keep(String connectionId, String entryId, InboxReceipt receipt);
}

typedef FilingAnswer = ({InboxOutcome outcome, String? why});

/// Files entries through a [RemoteInbox], by what [nextInboxStep] decides.
///
/// Every try reads the inbox anew, keeps the receipt, and sends one conditional
/// write. Filings for one folder take turns.
final class RemoteFiling implements ExplainedInboxStore {
  RemoteFiling({
    required this._inbox,
    required this._receipts,
    required this._folderOf,
    required this._stillGranted,
    required this._whyNot,
    required this._now,
  });

  // The inboxes of the account that is signed in, for a filing to one folder.
  final RemoteInbox Function(String folder) _inbox;
  final InboxReceipts _receipts;

  // The folder's id on the store while it is one of the owner's choices there.
  final String? Function(InboxRequest request) _folderOf;
  final bool Function(InboxRequest request) _stillGranted;

  // Why this server files nothing at all, for the AI.
  final String? Function() _whyNot;
  final DateTime Function() _now;

  final Map<String, Future<void>> _turns = {};

  /// How often a filing is tried while others change the inbox.
  static const int tries = 5;

  static const String signedOut = 'This server isn\'t signed in to OneDrive now. Its owner has to sign in on the setup page.';
  static const String unreachable = 'OneDrive can\'t be reached now. Call again later with the same entry_id.';
  static const String busy = 'OneDrive is too busy now. Call again later with the same entry_id.';
  static const String noFolder = 'The binder\'s folder isn\'t on OneDrive any more, or this server can\'t open it.';
  static const String withdrawn = 'What this server may do changed before the entry was sent, so it wasn\'t sent. Call again.';
  static const String binderChanged = 'The binder changed on OneDrive before the entry was added, so it wasn\'t added. Call again with the same entry_id.';
  static const String denied = 'Microsoft doesn\'t let this server open the binder\'s folder now. Its owner can look at it on OneDrive.';
  static const String refused = 'OneDrive refused the change. The file or the account may be read-only or locked.';
  static const String full = 'The OneDrive of this server\'s owner is full.';
  static const String changing = 'The inbox kept changing while the entry was to be added. Call again with the same entry_id.';
  static const String lost = 'OneDrive didn\'t say whether the entry was added. Call again with the same entry_id.';
  static const String notFound = 'An earlier call may have added this entry, but the inbox has changed since and doesn\'t show it. '
      'Ask the user to look in the inbox before anything is filed again.';
  static const String usedId = 'This entry_id was already used for another text or binder.';
  static const String notChosen = 'The binder\'s Inbox.md isn\'t set up as its inbox: it has no Noted header. The user can choose it in Noted.';
  static const String newer = 'The binder\'s inbox was made by a newer version of Noted, so this server doesn\'t change it.';
  static const String notUtf8 = 'The binder\'s Inbox.md holds bytes that aren\'t UTF-8 text, so this server doesn\'t change it.';
  static const String tooLarge = 'The binder\'s inbox is too large. The user has to clear it first.';
  static const String notAFile = 'What is named Inbox.md in the binder\'s folder isn\'t a file this server can read.';
  static const String otherCase = 'The binder\'s inbox must be one file named exactly Inbox.md.';
  static const String noFit = 'The entry can\'t be added to the inbox as it is now.';

  @override
  bool mayHold(String connectionId, String entryId) => switch (_receipts.of(connectionId, entryId)?.progress) {
    InboxProgress.pending || InboxProgress.landed => true,
    InboxProgress.refused || null => false,
  };

  @override
  Future<InboxOutcome> append(InboxRequest request) async => (await file(request)).outcome;

  @override
  Future<FilingAnswer> file(InboxRequest request) {
    final folder = request.folderId;
    final mine = (_turns[folder] ?? Future.value()).then((_) => _file(request));
    final turn = _turns[folder] = mine.then<void>((_) {}, onError: (_) {});
    turn.whenComplete(() {
      if (identical(_turns[folder], turn)) _turns.remove(folder);
    });
    return mine;
  }

  /// Completes when no filing runs any more.
  Future<void> get idle => Future.wait(_turns.values.toList());

  InboxReceipt? _receiptOf(InboxRequest r) => _receipts.of(r.connectionId, r.entryId);

  void _keep(InboxRequest r, InboxReceipt receipt) => _receipts.keep(r.connectionId, r.entryId, receipt);

  // Nothing was sent now, because of [why]. An earlier write may still be there.
  FilingAnswer _unsent(InboxRequest r, String why) =>
      (outcome: mayHold(r.connectionId, r.entryId) ? InboxOutcome.unknown : InboxOutcome.notFiled, why: why);

  InboxStep _decide(InboxRequest r, InboxReceipt? receipt, InboxContents? current) => nextInboxStep(
    r,
    receipt: receipt,
    others: _receipts.others(r.connectionId, r.entryId),
    current: current,
    now: _now(),
  );

  Future<FilingAnswer> _file(InboxRequest r) async {
    final kept = _receiptOf(r);
    if (kept != null) {
      if (kept.binderId != r.binderId || kept.folderId != r.folderId || kept.content != inboxContentHash(r)) {
        return (outcome: InboxOutcome.notFiled, why: usedId);
      }
      if (kept.progress == InboxProgress.landed) return (outcome: InboxOutcome.alreadyFiled, why: null);
    }
    if (_whyNot() case final why?) return _unsent(r, why);
    for (var i = 0; i < tries; i++) {
      final folder = _folderOf(r);
      if (folder == null) return _unsent(r, withdrawn);
      final inbox = _inbox(folder);
      bool mayGo() => _stillGranted(r) && _folderOf(r) == folder;

      final RemoteInboxState found;
      try {
        found = await inbox.read(folder);
      } on RemoteChanged {
        continue;
      } on Exception catch (e) {
        return _unsent(r, _whyOf(e));
      }
      if (!mayGo()) return _unsent(r, withdrawn);
      // Decided and kept in one step with that.
      final receipt = _receiptOf(r);
      final step = _decide(r, receipt, switch (found) {
        RemoteInboxFile() => (bytes: found.bytes, version: found.version),
        // What it would be decided for in a new one. No store has this version.
        RemoteInboxMissing() => (bytes: inboxNewFileBytes(), version: ''),
        RemoteInboxUnusable() => null,
      });
      switch (step) {
        case InboxDone(:final outcome, :final landed):
          if (landed) _keep(r, receipt!.withProgress(InboxProgress.landed));
          return (
            outcome: outcome,
            why: switch (outcome) {
              InboxOutcome.notFiled => _whyUnfit(r, found),
              InboxOutcome.unknown => notFound,
              _ => null,
            },
          );
        case final InboxWrite write when found is RemoteInboxFile:
          final done = await _write(r, inbox, folder, found, write, mayGo);
          if (done != null) return done;
        case InboxWrite():
          final why = await _make(r, inbox, folder, mayGo);
          if (why != null) return _unsent(r, why);
      }
    }
    return _unsent(r, changing);
  }

  // Makes an inbox without an entry, so the entry is added at a version like every
  // other. Whether it was this server that made it doesn't matter: the next try
  // looks. Returns why there can be none.
  Future<String?> _make(InboxRequest r, RemoteInbox inbox, String folder, bool Function() mayGo) async {
    final check = _BinderCheck(r, inbox, folder);
    try {
      final (:end, wasSent: _) = await inbox.create(folder, inboxNewFileBytes(), mayGo, mayCommit: check.isSame);
      return check.why ?? _whyEnded(end);
    } on Exception catch (e) {
      return _whyOf(e);
    }
  }

  // One conditional write. Null when the inbox had changed and nothing landed.
  Future<FilingAnswer?> _write(
    InboxRequest r,
    RemoteInbox inbox,
    String folder,
    RemoteInboxFile found,
    InboxWrite write,
    bool Function() mayGo,
  ) async {
    _keep(r, write.receipt);
    final check = _BinderCheck(r, inbox, folder);
    final RemoteWriteEnd end;
    try {
      (:end, wasSent: _) = await inbox.replace(folder, found, write.bytes, mayGo, mayCommit: check.isSame);
    } on Exception catch (e) {
      // No commit went out.
      _keep(r, write.ifRefused);
      return _unsent(r, _whyOf(e));
    }
    switch (end) {
      case RemoteWriteEnd.landed:
        return await _isThere(r, write.receipt, inbox, folder)
            ? (outcome: InboxOutcome.filed, why: null)
            : (outcome: InboxOutcome.unknown, why: lost);
      case RemoteWriteEnd.unanswered:
        return (outcome: InboxOutcome.unknown, why: lost);
      case RemoteWriteEnd.changed || RemoteWriteEnd.stopped || RemoteWriteEnd.refused || RemoteWriteEnd.full:
        // Not sent, or refused for certain.
        _keep(r, write.ifRefused);
        final why = check.why ?? _whyEnded(end);
        return why == null ? null : _unsent(r, why);
    }
  }

  // Whether the inbox shows the entry the store has confirmed.
  Future<bool> _isThere(InboxRequest r, InboxReceipt sent, RemoteInbox inbox, String folder) async {
    for (var i = 0; i < tries; i++) {
      final RemoteInboxState found;
      try {
        found = await inbox.read(folder);
      } on RemoteChanged {
        continue;
      } on Exception {
        return false;
      }
      if (found is! RemoteInboxFile) return false;
      final step = _decide(r, sent, (bytes: found.bytes, version: found.version));
      if (step is! InboxDone || !step.landed) return false;
      _keep(r, sent.withProgress(InboxProgress.landed));
      return true;
    }
    return false;
  }

  static String? _whyEnded(RemoteWriteEnd end) => switch (end) {
    RemoteWriteEnd.landed || RemoteWriteEnd.changed || RemoteWriteEnd.unanswered => null,
    RemoteWriteEnd.stopped => withdrawn,
    RemoteWriteEnd.refused => refused,
    RemoteWriteEnd.full => full,
  };

  static String _whyOf(Exception e) => switch (e) {
    SignedOutException() || RemoteUnauthorized() => signedOut,
    RemoteThrottled() => busy,
    RemoteNotFound() => noFolder,
    RemoteException(statusCode: 403) => denied,
    _ => unreachable,
  };

  static String _whyUnfit(InboxRequest r, RemoteInboxState found) {
    switch (found) {
      case RemoteInboxUnusable(:final why):
        return switch (why) {
          RemoteInboxProblem.folder || RemoteInboxProblem.notAFile => notAFile,
          RemoteInboxProblem.otherCase => otherCase,
          RemoteInboxProblem.tooLarge => tooLarge,
        };
      case RemoteInboxMissing():
        return noFit;
      case RemoteInboxFile(:final bytes):
        final file = InboxFile.parse(bytes, adopted: r.adopted);
        return switch (file.problem) {
          InboxFileProblem.notIdentified => notChosen,
          InboxFileProblem.notUtf8 => notUtf8,
          InboxFileProblem.tooLarge => tooLarge,
          null when file.hasHeader && file.version != inboxFormatVersion => newer,
          null => noFit,
        };
    }
  }
}

// The look at the binder file right before a commit: it allowed the filing, as it
// was when the call read it.
final class _BinderCheck {
  _BinderCheck(this._request, this._inbox, this._folder);

  final InboxRequest _request;
  final RemoteInbox _inbox;
  final String _folder;

  /// Why nothing may be committed.
  String? why;

  Future<bool> isSame() async {
    final file = _request.binderFile;
    try {
      if (file == null || !await _inbox.hasBinderFile(_folder, file)) why = RemoteFiling.binderChanged;
    } on Exception catch (e) {
      why = RemoteFiling._whyOf(e);
    }
    return why == null;
  }
}
