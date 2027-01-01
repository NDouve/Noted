// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:typed_data';

import 'package:noted_core/noted_core_read.dart';

import 'library.dart' show FolderState;

// Who a remote AI connection is and what it may reach. The connector keeps all
// of this in its own store, never in a binder (0278).

/// One AI's connection. [label] is the name the user gave it, shown in what it
/// files.
final class Connection {
  const Connection(this.id, this.label);

  final String id;
  final String label;
}

/// What a connection may do in a binder: read its Open and Privileged pages,
/// and with [readAndFile] add entries to its inbox too.
enum Permission { read, readAndFile }

/// What a call without the right project key gets from a bound binder.
enum Fallback {
  /// The binder doesn't exist for the call.
  nothing,

  /// The binder can be read, not filed to.
  readOnly,
}

/// A binder bound to a project phrase: a salt and a verifier
/// ([projectKeyHash]), never the phrase.
final class Binding {
  const Binding(this.salt, this.hash, this.fallback);

  /// A new binding for [key], which is the phrase derived with the grant
  /// store's salt ([deriveProjectKey]).
  factory Binding.forKey(Uint8List key, Fallback fallback) {
    final salt = newProjectSalt();
    return Binding(salt, projectKeyHash(key, salt), fallback);
  }

  final String salt;
  final String hash;
  final Fallback fallback;
}

/// What a connection was given in one binder. [folderId] is the binder's folder
/// in the storage, stable across renames.
final class Grant {
  const Grant(this.binderId, this.folderId, this.permission, [this.binding]);

  final String binderId;
  final String folderId;
  final Permission permission;
  final Binding? binding;
}

/// A connection's grants as they are now.
final class GrantSnapshot {
  GrantSnapshot(this.connection, this.revision, this.salt, List<Grant> grants) : grants = List.unmodifiable(grants);

  final Connection connection;

  /// Changes whenever anything here does.
  final String revision;

  /// The store's one salt for project keys: a phrase bound before a connection
  /// was made works for it too.
  final String salt;

  final List<Grant> grants;

  /// Whether every part can be used. One bad grant refuses the whole snapshot.
  bool get isValid {
    if (connection.id.isEmpty || revision.isEmpty || !isProjectSalt(salt)) return false;
    final binders = <String>{}, folders = <String>{};
    for (final g in grants) {
      if (g.binderId.isEmpty || g.folderId.isEmpty) return false;
      if (!binders.add(g.binderId) || !folders.add(g.folderId)) return false;
      final b = g.binding;
      if (b != null && (!isProjectSalt(b.salt) || !isProjectKeyHash(b.hash))) return false;
    }
    return true;
  }
}

/// Where a connector keeps its connections and grants.
abstract interface class GrantStore {
  /// The connection's grants, read now: it is asked on every call and nothing
  /// is kept between calls. Null when there is no such connection, or it was
  /// revoked.
  Future<GrantSnapshot?> read(String connectionId);
}

/// One binder folder's files as saved, read at one moment.
final class BinderFolder {
  BinderFolder(this.binderId, this.folderId, this.state, Map<String, List<int>?> files, {this.granted = true, this.isElsewhere = false})
    : files = Map.unmodifiable(files);

  final String binderId;
  final String folderId;
  final FolderState state;

  /// The files directly in the folder, by name; null for one that is there but
  /// can't be read (or isn't downloaded).
  final Map<String, List<int>?> files;

  /// Whether [files] come from another folder than the one [folderId] names, since
  /// the binder is there now. It is read, and nothing is filed to it.
  final bool isElsewhere;

  /// False for another binder the connector serves: its files count when page
  /// ids with two copies are found, and nothing else of it is used.
  final bool granted;
}

/// Where a connector reads binder folders.
abstract interface class FolderSource {
  /// The folder of each of [grants] (one that is gone as [FolderState.absent]),
  /// and every other binder the connector serves, not [BinderFolder.granted].
  /// A link in a folder is given as a file that can't be read.
  ///
  /// Throws a [StorageUnavailable] when the storage can't be reached and there is
  /// nothing whole to answer from.
  Future<List<BinderFolder>> read(List<Grant> grants);
}

/// A [FolderSource] that may answer from an earlier copy of the storage.
abstract interface class CopiedFolderSource implements FolderSource {
  /// As [read], and what a reader has to know about the copy's age: null when
  /// the folders were read now.
  Future<({List<BinderFolder> folders, String? warning})> readCopy(List<Grant> grants);
}

/// Why there are no folders to answer from: [message] is a fixed sentence, told
/// to the AI.
final class StorageUnavailable implements Exception {
  const StorageUnavailable(this.message);

  final String message;

  @override
  String toString() => 'StorageUnavailable: $message';
}

/// Where a connector logs its calls, in the format of the local server's log.
abstract interface class AuditSink {
  /// [binderId] is the binder that [entry]'s target was read from or is, or null
  /// when nothing was reached.
  Future<void> record(AiMcpLogEntry entry, {String? binderId});
}
