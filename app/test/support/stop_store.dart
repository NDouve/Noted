// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:noted_core/noted_core.dart';

import 'trouble_world.dart';

/// Where a save stops.
enum Stop { read, write, publish, check }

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
