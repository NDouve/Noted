// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/noted_core.dart';

// A store whose next compare-and-swap replace first runs [beforeReplaceOnce].
class GateStore extends PageStore {
  GateStore(super.directory);

  Future<void> Function()? beforeReplaceOnce;
  int replaces = 0;

  // Runs once, first in the next read of a page's text (another writer landing).
  Future<void> Function()? beforeReadOnce;

  // Thrown by every replace while set (a passing failure that persists).
  Object? failReplace;

  // Runs once, right after the next saveIfUnchanged returned (the new file is
  // published and the old one dropped): a test throws from it (a failure in the
  // tail of a publish) or changes the folder.
  Future<void> Function()? afterSaveOnce;

  // As [afterSaveOnce], for the next new page.
  Future<void> Function()? afterNewOnce;

  @override
  Future<bool> saveNewText(
    NotedPage page,
    String text, {
    Future<void> Function()? beforePublish,
    void Function(FileStamp?)? onPublishStamp,
    String? at,
    bool Function()? stillAllowed,
    CoordinationCheck? expect,
  }) async {
    final made = await super.saveNewText(
      page,
      text,
      beforePublish: beforePublish,
      onPublishStamp: onPublishStamp,
      at: at,
      stillAllowed: stillAllowed,
      expect: expect,
    );
    final after = afterNewOnce;
    afterNewOnce = null;
    if (made) await after?.call();
    return made;
  }

  @override
  Future<String> readText(String pageId) async {
    final hook = beforeReadOnce;
    beforeReadOnce = null;
    await hook?.call();
    return super.readText(pageId);
  }

  // A closed merge publishes at the original's own path and reads it back
  // there: the same gates apply to that publish, and [beforeReadOnce] runs right
  // after it (another writer landing between the publish and the read-back).
  @override
  Future<ReplaceResult> publishAtIfUnchanged(
    String path,
    NotedPage page,
    String expectedText, {
    void Function()? beforeMoveAside,
    void Function()? afterRead,
    void Function()? beforePublish,
    void Function()? beforeRestore,
    Future<void> Function(String path)? beforeAsideDelete,
    Future<void> Function(String path)? beforeFinalCheck,
    Future<void> Function(String path)? afterFinalRead,
    void Function(FileStamp?)? onPublishStamp,
    bool Function()? stillAllowed,
    bool Function()? stillRedundant,
    CoordinationCheck? expect,
  }) async {
    replaces++;
    final fail = failReplace;
    if (fail != null) throw fail;
    final gate = beforeReplaceOnce;
    beforeReplaceOnce = null;
    await gate?.call();
    final r = await super.publishAtIfUnchanged(
      path,
      page,
      expectedText,
      beforeMoveAside: beforeMoveAside,
      afterRead: afterRead,
      beforePublish: beforePublish,
      beforeRestore: beforeRestore,
      beforeAsideDelete: beforeAsideDelete,
      beforeFinalCheck: beforeFinalCheck,
      afterFinalRead: afterFinalRead,
      onPublishStamp: onPublishStamp,
      stillAllowed: stillAllowed, stillRedundant: stillRedundant,
      expect: expect,
    );
    final hook = beforeReadOnce;
    beforeReadOnce = null;
    await hook?.call();
    return r;
  }

  @override
  Future<ReplaceResult> saveIfUnchanged(
    NotedPage page,
    String? expectedText, {
    void Function()? beforeMoveAside,
    void Function()? afterRead,
    void Function()? beforePublish,
    void Function()? beforeRestore,
    Future<void> Function(String path)? beforeAsideDelete,
    Future<void> Function(String path)? beforeFinalCheck,
    Future<void> Function(String path)? afterFinalRead,
    void Function(FileStamp?)? onPublishStamp,
    bool Function()? stillAllowed,
    bool Function()? stillRedundant,
    CoordinationCheck? expect,
  }) async {
    replaces++;
    final fail = failReplace;
    if (fail != null) throw fail;
    final gate = beforeReplaceOnce;
    beforeReplaceOnce = null;
    await gate?.call();
    final r = await super.saveIfUnchanged(
      page,
      expectedText,
      beforeMoveAside: beforeMoveAside,
      afterRead: afterRead,
      beforePublish: beforePublish,
      beforeRestore: beforeRestore,
      beforeAsideDelete: beforeAsideDelete,
      beforeFinalCheck: beforeFinalCheck,
      afterFinalRead: afterFinalRead,
      onPublishStamp: onPublishStamp,
      stillAllowed: stillAllowed, stillRedundant: stillRedundant,
      expect: expect,
    );
    final after = afterSaveOnce;
    afterSaveOnce = null;
    if (r.replaced) await after?.call();
    return r;
  }
}
