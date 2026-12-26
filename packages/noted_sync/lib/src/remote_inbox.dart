// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:typed_data';

/// The one file Noted's remote server writes on a remote store: the inbox
/// directly in a binder's folder. It stands beside `RemoteDriver`, which only
/// reads, and takes no name or path: nothing else can be written through it.
///
/// Every write is conditional and is sent once. A call throws a
/// `RemoteException` or a `SignedOutException` only when nothing it sent can
/// change the inbox; what a commit came to is always a [RemoteWrite].
abstract interface class RemoteInbox {
  /// The inbox of the folder [folderId] as it is now.
  Future<RemoteInboxState> read(String folderId);

  /// Makes the inbox with [bytes], if there is still none.
  ///
  /// [mayGo] is asked before each request, once its connection is there and in the
  /// same uninterrupted step as it is sent; once it says no, nothing more goes out.
  /// [mayCommit] is asked once, right before the commit and before the last
  /// [mayGo]; it doesn't throw.
  Future<RemoteWrite> create(
    String folderId,
    Uint8List bytes,
    bool Function() mayGo, {
    Future<bool> Function()? mayCommit,
  });

  /// Replaces [found] with [bytes], if the inbox is still at its version.
  /// [mayGo] and [mayCommit] as for [create].
  Future<RemoteWrite> replace(
    String folderId,
    RemoteInboxFile found,
    Uint8List bytes,
    bool Function() mayGo, {
    Future<bool> Function()? mayCommit,
  });

  /// Whether the binder file of the folder [folderId] is there with [bytes] now.
  /// Throws as [read].
  Future<bool> hasBinderFile(String folderId, List<int> bytes);
}

/// What stands at the inbox's name.
sealed class RemoteInboxState {
  const RemoteInboxState();
}

final class RemoteInboxMissing extends RemoteInboxState {
  const RemoteInboxMissing();
}

/// Something that is no inbox file: it stays as it is.
final class RemoteInboxUnusable extends RemoteInboxState {
  const RemoteInboxUnusable(this.why);

  final RemoteInboxProblem why;
}

enum RemoteInboxProblem {
  /// A folder has the name.
  folder,

  /// No file with its bytes on the store: a shortcut, a notebook, a placeholder.
  notAFile,

  /// The name in other upper and lower case.
  otherCase,
  tooLarge,
}

/// The inbox, whole and at one version.
final class RemoteInboxFile extends RemoteInboxState {
  const RemoteInboxFile({
    required this.id,
    required this.bytes,
    required this.version,
  });

  final String id;
  final Uint8List bytes;

  /// The store's own version (an entity tag), which never comes back for later
  /// contents, also when they are the same bytes again.
  final String version;
}

/// What a write came to. [wasSent] is whether the commit went out: while it
/// didn't, the inbox is as it was, whatever [end] says.
typedef RemoteWrite = ({RemoteWriteEnd end, bool wasSent});

enum RemoteWriteEnd {
  /// The store confirmed the commit.
  landed,

  /// The store refused it, because the inbox had changed (or was there already).
  changed,

  /// `mayGo` or `mayCommit` said no.
  stopped,

  /// The store refused it for another reason.
  refused,

  /// The store has no room for it.
  full,

  /// The commit was sent and there is no answer that says what became of it.
  unanswered,
}
