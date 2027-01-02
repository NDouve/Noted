// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted_core/noted_core.dart';

/// An alias name no other call of this test run used: a request for Writer
/// codes names one per box (0272).
String testAlias() => 'Box ${_next++}';
int _next = 1;

/// The alias folder a test's service uses, always beside its data folder: a test
/// never reaches the user's real store.
Directory aliasFolderOf(Directory data) => Directory('${data.path}/aliases');

/// The entries of a request_writer_code answer, each with the code its alias
/// holds under `code`: what a chat given the alias would send. A refused entry,
/// or one whose alias isn't saved, stays as it is (no `code`).
List<Map<String, Object?>> withCodes(
  AiAccessService service,
  Iterable<Map<String, Object?>> entries,
) {
  final file = service.aliases!.read();
  return [
    for (final e in entries)
      {
        ...e,
        if (e['alias'] is String && file.named(e['alias']! as String) != null)
          'code': file.named(e['alias']! as String)!.code,
      },
  ];
}

/// A store for tests that are not about who may read its file: the real one starts a
/// process for that (`chmod`, `icacls`) at each check and each save, and a machine
/// that is busy or short of memory may not start it. [restricts] answers in its
/// place. A save that fails is named in the log.
class InProcessAliasStore extends AiAliasStore {
  InProcessAliasStore(super.dir, {bool Function()? restricts})
    : super(
        restrict: (_) => restricts?.call() ?? true,
        restrictFolder: (dir) {
          dir.createSync(recursive: true);
          return true;
        },
      );

  @override
  AiAliasSave save(String name, String code, {String? replacesCodeId}) {
    final r = super.save(name, code, replacesCodeId: replacesCodeId);
    if (r != AiAliasSave.saved) debugPrint('Saving an alias answered ${r.name}');
    return r;
  }
}

/// A store that checks fine and then cannot save (the name was taken meanwhile,
/// or the folder went away); [onSave] runs first, so a test can break something
/// else at that moment.
class FailingSaveAliasStore extends InProcessAliasStore {
  FailingSaveAliasStore(super.dir, {this.onSave});

  final void Function()? onSave;

  @override
  AiAliasSave save(String name, String code, {String? replacesCodeId}) {
    onSave?.call();
    return AiAliasSave.busy;
  }
}

/// A store whose single-try read fails while [held] is set, as when another
/// program holds the file (a sharing violation).
class HeldReadAliasStore extends AiAliasStore {
  HeldReadAliasStore(super.dir);

  bool held = false;

  @override
  AiAliasFile readOnce() {
    if (held) throw const FileSystemException('held by another program');
    return super.readOnce();
  }
}

/// A page store whose saves wait for [gate] while it is set, and fail while
/// [failWrites] is set (checked after the wait): a save held before it is
/// published, then let go or failed.
class GatedPageStore extends PageStore {
  GatedPageStore(super.directory);

  Completer<void>? gate;
  bool failWrites = false;

  /// How many saves reached the gate.
  int held = 0;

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
    final g = gate;
    if (g != null) {
      held++;
      await g.future;
    }
    if (failWrites) throw const FileSystemException('disk full');
    return super.saveIfUnchanged(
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
      stillAllowed: stillAllowed,
      stillRedundant: stillRedundant,
      expect: expect,
    );
  }
}

/// What a [GatedBinderStore] does, shared by all its instances (the notebook
/// makes a store for each use): updates wait for [gate] while it is set, and
/// are refused while [fail] is set (checked after the wait).
class BinderGate {
  Completer<void>? gate;
  bool fail = false;

  /// How many updates reached the gate.
  int held = 0;
}

/// A binder store whose updates follow its [BinderGate]: the binder file's save
/// held before it is published, then let go or failed.
class GatedBinderStore extends BinderStore {
  GatedBinderStore(super.directory, this.control);

  final BinderGate control;

  @override
  Future<BinderUpdate> update(
    BinderDelta d, {
    bool Function()? stillAllowed,
    void Function()? beforeMoveAside,
    void Function()? afterRead,
    void Function()? beforePublish,
    void Function()? beforeRestore,
  }) async {
    final g = control.gate;
    if (g != null) {
      control.held++;
      await g.future;
    }
    if (control.fail) return const BinderRefused(BinderRefusal.inUse, 'simulated');
    return super.update(
      d,
      stillAllowed: stillAllowed,
      beforeMoveAside: beforeMoveAside,
      afterRead: afterRead,
      beforePublish: beforePublish,
      beforeRestore: beforeRestore,
    );
  }
}
