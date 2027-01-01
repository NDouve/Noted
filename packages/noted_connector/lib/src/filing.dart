// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:typed_data';

import 'package:noted_mcp/noted_mcp.dart';
import 'package:noted_sync/noted_sync.dart';

export 'package:noted_mcp/noted_mcp.dart' show FilingAnswer, InboxReceipts;

/// Files entries through a [RemoteInbox], by [InboxFiler]'s loop. Filings for one
/// folder take turns.
final class RemoteFiling implements ExplainedInboxStore {
  RemoteFiling({
    required this._inbox,
    required InboxReceipts receipts,
    required this._folderOf,
    required this._stillGranted,
    required this._whyNot,
    required DateTime Function() now,
  }) : _filer = InboxFiler(receipts: receipts, now: now, lost: lost);

  // The inboxes of the account that is signed in, for a filing to one folder.
  final RemoteInbox Function(String folder) _inbox;
  final InboxFiler _filer;

  // The folder's id on the store while it is one of the owner's choices there.
  final String? Function(InboxRequest request) _folderOf;
  final bool Function(InboxRequest request) _stillGranted;

  // Why this server files nothing at all, for the AI.
  final String? Function() _whyNot;

  final Map<String, Future<void>> _turns = {};

  /// How often a filing is tried while others change the inbox.
  static const int tries = InboxFiler.tries;

  static const String signedOut = 'This server isn\'t signed in to OneDrive now. Its owner has to sign in on the setup page.';
  static const String unreachable = 'OneDrive can\'t be reached now. Call again later with the same entry_id.';
  static const String busy = 'OneDrive is too busy now. Call again later with the same entry_id.';
  static const String noFolder = 'The binder\'s folder isn\'t on OneDrive any more, or this server can\'t open it.';
  static const String withdrawn = InboxFiler.withdrawn;
  static const String binderChanged = 'The binder changed on OneDrive before the entry was added, so it wasn\'t added. Call again with the same entry_id.';
  static const String denied = 'Microsoft doesn\'t let this server open the binder\'s folder now. Its owner can look at it on OneDrive.';
  static const String refused = 'OneDrive refused the change. The file or the account may be read-only or locked.';
  static const String full = 'The OneDrive of this server\'s owner is full.';
  static const String changing = InboxFiler.changing;
  static const String lost = 'OneDrive didn\'t say whether the entry was added. Call again with the same entry_id.';
  static const String notFound = InboxFiler.notFound;
  static const String usedId = InboxFiler.usedId;
  static const String notChosen = InboxFiler.notChosen;
  static const String newer = InboxFiler.newer;
  static const String notUtf8 = InboxFiler.notUtf8;
  static const String tooLarge = InboxFiler.tooLarge;
  static const String notAFile = InboxFiler.notAFile;
  static const String otherCase = InboxFiler.otherCase;
  static const String noFit = InboxFiler.noFit;

  @override
  bool mayHold(String connectionId, String entryId) => _filer.mayHold(connectionId, entryId);

  @override
  Future<InboxOutcome> append(InboxRequest request) async => (await file(request)).outcome;

  @override
  Future<FilingAnswer> file(InboxRequest request) {
    final folder = request.folderId;
    final mine = (_turns[folder] ?? Future.value()).then((_) => _filer.file(request, whyNot: _whyNot, placeNow: () => _placeOf(request)));
    final turn = _turns[folder] = mine.then<void>((_) {}, onError: (_) {});
    turn.whenComplete(() {
      if (identical(_turns[folder], turn)) _turns.remove(folder);
    });
    return mine;
  }

  /// Completes when no filing runs any more.
  Future<void> get idle => Future.wait(_turns.values.toList());

  ({InboxPlace? place, String why}) _placeOf(InboxRequest r) {
    final folder = _folderOf(r);
    if (folder == null) return (place: null, why: withdrawn);
    return (place: _RemotePlace(r, _inbox(folder), folder, () => _stillGranted(r) && _folderOf(r) == folder), why: '');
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
}

// The file as the store gave it: a write is conditional on that.
final class _RemoteSeen extends InboxSeen {
  _RemoteSeen(this.file) : super((bytes: file.bytes, version: file.version));

  final RemoteInboxFile file;
}

// One binder's inbox on OneDrive, for one try.
final class _RemotePlace implements InboxPlace {
  _RemotePlace(this._request, this.inbox, this.folder, this._mayGo);

  final InboxRequest _request;
  final RemoteInbox inbox;
  final String folder;
  final bool Function() _mayGo;

  @override
  bool mayGo() => _mayGo();

  @override
  Future<InboxLook> look() async {
    try {
      return switch (await inbox.read(folder)) {
        final RemoteInboxFile file => _RemoteSeen(file),
        RemoteInboxMissing() => const InboxAbsent(),
        RemoteInboxUnusable(:final why) => InboxUnfit(switch (why) {
          RemoteInboxProblem.folder || RemoteInboxProblem.notAFile => InboxFiler.notAFile,
          RemoteInboxProblem.otherCase => InboxFiler.otherCase,
          RemoteInboxProblem.tooLarge => InboxFiler.tooLarge,
        }),
      };
    } on RemoteChanged {
      return const InboxUnread(null);
    } on Exception catch (e) {
      return InboxUnread(RemoteFiling._whyOf(e));
    }
  }

  @override
  Future<String?> make(Uint8List header) async {
    final check = _BinderCheck(_request, inbox, folder);
    try {
      final (:end, wasSent: _) = await inbox.create(folder, header, _mayGo, mayCommit: check.isSame);
      return check.why ?? RemoteFiling._whyEnded(end);
    } on Exception catch (e) {
      return RemoteFiling._whyOf(e);
    }
  }

  @override
  Future<({InboxSent sent, String? why})> replace(InboxSeen found, Uint8List bytes) async {
    final check = _BinderCheck(_request, inbox, folder);
    final RemoteWriteEnd end;
    try {
      (:end, wasSent: _) = await inbox.replace(folder, (found as _RemoteSeen).file, bytes, _mayGo, mayCommit: check.isSame);
    } on Exception catch (e) {
      // No commit went out.
      return (sent: InboxSent.not, why: RemoteFiling._whyOf(e));
    }
    return switch (end) {
      RemoteWriteEnd.landed => (sent: InboxSent.landed, why: null),
      RemoteWriteEnd.unanswered => (sent: InboxSent.unsure, why: null),
      RemoteWriteEnd.changed || RemoteWriteEnd.stopped || RemoteWriteEnd.refused || RemoteWriteEnd.full => (
        sent: InboxSent.not,
        why: check.why ?? RemoteFiling._whyEnded(end),
      ),
    };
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
