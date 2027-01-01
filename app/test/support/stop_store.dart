// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io';

import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';

import 'trouble_world.dart';

/// Where a save stops: behind another job ([StopStore.stopAt]), at its look at the
/// page file, before its write, with the page's old file aside, with the new one in
/// place, or at the look at the folder after a write that failed.
enum Stop { queue, read, write, publish, check, folder }

/// A page folder in which a save stops at [at], until [returns] completes.
class StopStore extends FailStore {
  StopStore(super.directory);
  Stop? at;
  Completer<void> returns = Completer<void>();

  /// How many saves have stopped.
  int stopped = 0;

  /// How many wait now, for [returns] or for as long as they take.
  int waiting = 0;

  Future<void> _wait(Future<void> f) async {
    waiting++;
    try {
      await f;
    } finally {
      waiting--;
    }
  }

  /// The next save that puts the page in place can't confirm that it did.
  bool unconfirmed = false;

  /// How long each save takes.
  Duration slow = Duration.zero;

  /// The saves of [nb] stop at [s] from now on.
  void stopAt(Notebook nb, Stop? s) {
    at = s;
    if (s == Stop.queue) nb.runOnChainForTest(() => pause(Stop.queue)).ignore();
  }


  bool _failed = false;

  @override
  Directory get directory => _failed ? _StoppedFolder(super.directory, this) : super.directory;

  /// For [debugAfterMoveAside]: a page's save stops at its publish. That hook is asked for
  /// every file that is replaced: recovery's own, as when it marks an entry, never stops.
  Future<void> pauseAtPublish(String target) async {
    if (File(target).parent.uri.pathSegments.lastWhere((s) => s.isNotEmpty) != 'recovery') await pause(Stop.publish);
  }

  Future<void> pause(Stop s) async {
    if (at != s) return;
    stopped++;
    await _wait(returns.future);
  }

  @override
  Future<ReplaceResult> saveIfUnchanged(
    NotedPage page,
    String? expectedText, {
    void Function()? beforeMoveAside,
    void Function()? afterRead,
    void Function()? beforePublish,
    void Function()? beforeRestore,
    void Function(FileStamp?)? onPublishStamp,
    Future<void> Function(String path)? beforeAsideDelete,
    Future<void> Function(String path)? beforeFinalCheck,
    Future<void> Function(String path)? afterFinalRead,
    bool Function()? stillAllowed,
    bool Function()? stillRedundant,
    CoordinationCheck? expect,
  }) async {
    await pause(Stop.write);
    if (at == Stop.folder) {
      _failed = true;
      throw const FileSystemException('The drive went away');
    }
    if (slow > Duration.zero) await _wait(Future<void>.delayed(slow));
    final r = await super.saveIfUnchanged(
      page,
      expectedText,
      beforeMoveAside: beforeMoveAside,
      afterRead: afterRead,
      beforePublish: beforePublish,
      beforeRestore: beforeRestore,
      onPublishStamp: onPublishStamp,
      beforeAsideDelete: beforeAsideDelete,
      beforeFinalCheck: (path) async {
        await beforeFinalCheck?.call(path);
        await pause(Stop.check);
      },
      afterFinalRead: afterFinalRead,
      stillAllowed: stillAllowed,
      stillRedundant: stillRedundant,
      expect: expect,
    );
    if (!unconfirmed || !r.replaced) return r;
    unconfirmed = false;
    return const ReplaceResult(ReplaceOutcome.publishedUnconfirmed);
  }
}

// The folder of a store right after a write to it failed: the next question
// whether it is there stops.
class _StoppedFolder implements Directory {
  _StoppedFolder(this._real, this._store);
  final Directory _real;
  final StopStore _store;

  @override
  String get path => _real.path;
  @override
  Directory get parent => _real.parent;
  @override
  bool existsSync() => _real.existsSync();
  @override
  Stream<FileSystemEntity> list({bool recursive = false, bool followLinks = true}) => _real.list(recursive: recursive, followLinks: followLinks);
  @override
  List<FileSystemEntity> listSync({bool recursive = false, bool followLinks = true}) => _real.listSync(recursive: recursive, followLinks: followLinks);

  @override
  Future<bool> exists() async {
    _store._failed = false;
    await _store.pause(Stop.folder);
    return _real.exists();
  }

  @override
  Object? noSuchMethod(Invocation invocation) => throw UnsupportedError('${invocation.memberName}');
}
