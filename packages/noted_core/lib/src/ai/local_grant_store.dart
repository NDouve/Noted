// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import '../model/ids.dart' show randomBytesBase64Url;
import 'ai_alias_store.dart'
    show AiAliasFolderRestrict, AiAliasRestrict, restrictFolderToCurrentUser, restrictToCurrentUser;
import 'local_grants.dart';
import 'locked_file.dart';
import 'project_binding.dart' show newProjectSalt;

/// How a change to the grants file ended.
enum LocalGrantSave {
  /// Done: the file has the new set, read back after the rename.
  saved,

  /// The file isn't the one the caller read (another window changed it): nothing
  /// changed. Read again.
  changed,

  /// The new set isn't valid (a field, or a binder or folder twice): nothing
  /// changed.
  invalid,

  /// The file is in use (the lock or the rename didn't come free in time):
  /// nothing changed.
  busy,

  /// The file is there and can't be used (`LocalGrantsProblem`): it is never
  /// overwritten. The server gives nothing on it either.
  unusable,

  /// The folder or the file could not be restricted to the current user: nothing
  /// changed.
  notRestricted,

  /// Any other failure before the rename: nothing changed.
  failed,

  /// The rename was done and the file then didn't read back as written. Read
  /// again to see what holds.
  unconfirmed,
}

/// The publisher of the grants file (`local-grants.json`), for the app only: the
/// MCP server never imports this file (invariant 4).
///
/// The setup screen's four calls:
/// - [read]: the grants now, or the reason there are none;
/// - [publish]: a whole new set over the one that was read;
/// - [removeAll]: no grants;
/// - [startOver]: no grants, in the place of a damaged file, which is kept.
///
/// Each change is one atomic rename, under the lock, of a restricted and flushed
/// temporary file, so a reader sees the old set or the new one. A change that
/// ends in anything but [LocalGrantSave.saved] or [LocalGrantSave.unconfirmed]
/// has left the old file as it was.
///
/// The order around a change is the caller's: when a binder is added, its Reader
/// code is saved and approved first and the set published last; when one is
/// taken away, the set without it is published first and its Reader code revoked
/// after [LocalGrantSave.saved].
class LocalGrantStore {
  LocalGrantStore(
    this.dir, {
    this.lockTimeout = const Duration(seconds: 2),
    this.renameWindow = const Duration(seconds: 1),
    AiAliasRestrict? restrict,
    AiAliasFolderRestrict? restrictFolder,
    this.onStep,
  }) : restrict = restrict ?? restrictToCurrentUser,
       restrictFolder = restrictFolder ?? restrictFolderToCurrentUser;

  /// The private folder of the saved names (`aiAliasDirectoryPath`). A test
  /// passes a scratch folder.
  final Directory dir;

  /// How long a change waits for the lock.
  final Duration lockTimeout;

  /// How long a sharing violation (the server has the file open) is tried again.
  final Duration renameWindow;

  final AiAliasRestrict restrict;
  final AiAliasFolderRestrict restrictFolder;

  /// Test hook: called with `lock`, `read`, `created`, `restricted`, `written`
  /// and `renamed` as a change passes each step ([startOver] also `kept`, after
  /// `read`). A test throws from it to stop there, as a crash would.
  final void Function(String step)? onStep;

  File get file => File('${dir.path}${Platform.pathSeparator}$localGrantsFileName');

  /// The revision the last change wrote, for the caller's next [publish]; null
  /// when it wrote none. A read after the change could find another window's.
  String? get wrote => _wrote;
  String? _wrote;

  /// The grants as they are now, or why there are none
  /// ([LocalGrantsFile.problem]). `missing` means nothing was set up; with any
  /// other problem the file is kept as it is and [publish] answers
  /// [LocalGrantSave.unusable].
  LocalGrantsFile read() {
    final deadline = DateTime.now().add(renameWindow);
    while (true) {
      try {
        return LocalGrantsFile.parse(utf8.decode(file.readAsBytesSync()));
      } on PathNotFoundException {
        return const LocalGrantsFile.none(LocalGrantsProblem.missing);
      } on FormatException {
        return const LocalGrantsFile.none(LocalGrantsProblem.damaged);
      } on FileSystemException {
        if (DateTime.now().isAfter(deadline)) return const LocalGrantsFile.none(LocalGrantsProblem.unreadable);
        sleep(const Duration(milliseconds: 20));
      }
    }
  }

  /// Publishes [grants] as the whole new set, with a new revision.
  ///
  /// [replaces] is the revision of the set the caller read, or null when there
  /// was no file; anything else there now is [LocalGrantSave.changed]. [salt] is
  /// what the keys of the bindings were derived with: the salt of the set read,
  /// or a `newProjectSalt` when there was none.
  LocalGrantSave publish(List<LocalGrant> grants, {required String salt, required String? replaces}) =>
      _change((cur) => cur?.revision == replaces ? (salt: salt, grants: grants) : null);

  /// Takes every grant away, whatever they were, and keeps the salt. With no
  /// file there is nothing to do. A file that can't be used is kept
  /// ([LocalGrantSave.unusable]): it gives nothing.
  LocalGrantSave removeAll() {
    if (read().problem == LocalGrantsProblem.missing) return LocalGrantSave.saved;
    return _change((cur) => (salt: cur?.salt ?? newProjectSalt(), grants: const []));
  }

  /// Puts an empty set in the place of a damaged file, and keeps that file
  /// beside it as `local-grants.json.damaged-RANDOM`. Any other file, one a newer
  /// Noted made included, is left as it is ([LocalGrantSave.changed]).
  ///
  /// The damaged file is kept before the new set is written: stopped in between,
  /// there is no file, which gives as little as the damaged one did.
  LocalGrantSave startOver() => _locked((cur) {
    if (cur.problem != LocalGrantsProblem.damaged) return LocalGrantSave.changed;
    file.renameSync('${file.path}.damaged-${randomBytesBase64Url(8)}');
    onStep?.call('kept');
    return _write(newProjectSalt(), const []);
  });

  LocalGrantSave _change(({String salt, List<LocalGrant> grants})? Function(LocalGrants? cur) next) => _locked((cur) {
    if (cur.problem != null && cur.problem != LocalGrantsProblem.missing) return LocalGrantSave.unusable;
    final set = next(cur.grants);
    return set == null ? LocalGrantSave.changed : _write(set.salt, set.grants);
  });

  LocalGrantSave _write(String salt, List<LocalGrant> grants) {
    final revision = randomBytesBase64Url(32);
    final text = LocalGrants(revision: revision, salt: salt, grants: grants).write();
    // What the server would refuse is never written.
    if (LocalGrantsFile.parse(text).problem != null) return LocalGrantSave.invalid;
    final done = _publish(utf8.encode(text));
    if (done == LocalGrantSave.saved || done == LocalGrantSave.unconfirmed) _wrote = revision;
    return done;
  }

  // Runs [change] with the file as it is under the lock.
  LocalGrantSave _locked(LocalGrantSave Function(LocalGrantsFile cur) change) {
    _wrote = null;
    try {
      if (!restrictFolder(dir)) return LocalGrantSave.notRestricted;
      return withFileLock(file, () {
        onStep?.call('lock');
        _sweepTemporary();
        final cur = read();
        onStep?.call('read');
        return change(cur);
      }, timeout: lockTimeout);
    } on FileLockTimeout {
      return LocalGrantSave.busy;
    } on FileSystemException {
      return LocalGrantSave.failed;
    }
  }

  LocalGrantSave _publish(List<int> bytes) {
    final tmp = File('${file.path}.${randomBytesBase64Url(8)}.tmp');
    tmp.createSync(exclusive: true);
    onStep?.call('created');
    if (!restrict(tmp)) {
      _deleteQuietly(tmp);
      return LocalGrantSave.notRestricted;
    }
    onStep?.call('restricted');
    try {
      tmp.writeAsBytesSync(bytes, flush: true);
      if (!_holds(tmp, bytes)) throw FileSystemException('Did not read back', tmp.path);
    } on FileSystemException {
      _deleteQuietly(tmp);
      return LocalGrantSave.failed;
    }
    onStep?.call('written');
    final deadline = DateTime.now().add(renameWindow);
    while (true) {
      try {
        tmp.renameSync(file.path);
        break;
      } on FileSystemException catch (e) {
        if (!_isSharing(e) || DateTime.now().isAfter(deadline)) {
          _deleteQuietly(tmp);
          return _isSharing(e) ? LocalGrantSave.busy : LocalGrantSave.failed;
        }
        sleep(const Duration(milliseconds: 20));
      }
    }
    onStep?.call('renamed');
    return _holds(file, bytes) ? LocalGrantSave.saved : LocalGrantSave.unconfirmed;
  }

  static bool _holds(File f, List<int> bytes) {
    try {
      final now = f.readAsBytesSync();
      if (now.length != bytes.length) return false;
      for (var i = 0; i < bytes.length; i++) {
        if (now[i] != bytes[i]) return false;
      }
      return true;
    } on FileSystemException {
      return false;
    }
  }

  // A rename over a file another process has open, on Windows.
  static bool _isSharing(FileSystemException e) {
    final c = e.osError?.errorCode;
    return Platform.isWindows && (c == 5 || c == 32 || c == 33);
  }

  // A temporary file found while the lock is held is stale, whatever its age.
  void _sweepTemporary() {
    try {
      for (final e in dir.listSync(followLinks: false)) {
        final n = e.path.split(RegExp(r'[\\/]')).last;
        if (e is File && n.startsWith('$localGrantsFileName.') && n.endsWith('.tmp')) _deleteQuietly(e);
      }
    } on FileSystemException {
      // The next change tries again.
    }
  }

  static void _deleteQuietly(File f) {
    try {
      if (f.existsSync()) f.deleteSync();
    } on FileSystemException {
      // Left for the next change's sweep.
    }
  }
}
