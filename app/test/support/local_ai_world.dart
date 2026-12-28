// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted/src/ai/local_ai_service.dart';
import 'package:noted/src/notebook.dart' show BinderSection;
import 'package:noted_core/noted_core.dart';

import 'alias_world.dart';

/// An [AliasWorld] with a second binder and the local AI setup over it, with a
/// failure to switch on at each step. All of it in scratch folders.
class LocalAiWorld {
  LocalAiWorld._(this.world, this.second) {
    access = BreakableAccess(world.data, BreakableAliases(world.aliasDir));
    grants = LocalGrantStore(
      world.aliasDir,
      restrict: (_) => true,
      restrictFolder: (_) => mayRestrict,
      onStep: (step) => onStep?.call(step),
    );
    ai = service();
  }

  static Future<LocalAiWorld> boot() async {
    final world = await AliasWorld.boot();
    final folder = await Directory('${world.root.path}/Home').create();
    return LocalAiWorld._(world, (await world.nb.addBinder(folder.path)).path);
  }

  final AliasWorld world;

  /// The keys of the two binders: Work (Open) and Home (as a new binder is).
  String get first => world.binderPath;
  final String second;

  late final BreakableAccess access;
  late final LocalGrantStore grants;
  late LocalAiService ai;

  bool mayRestrict = true;
  void Function(String step)? onStep;

  /// How many keys were derived.
  int derived = 0;

  /// The service, over other [binders] than the notebook's when given.
  LocalAiService service({List<BinderSection> Function()? binders}) => LocalAiService(
    access: access,
    grants: grants,
    binders: binders ?? () => world.nb.binders,
    derive: derive,
    findServer: () => null,
  );

  Future<Uint8List> derive(String phrase, String salt) async {
    derived++;
    return deriveProjectKey(phrase, salt, iterations: 1);
  }

  File get file => grants.file;
  List<LocalGrant> get onDisk => grants.read().grants?.grants ?? const [];
  LocalBinderRow row(String key) => ai.rows.singleWhere((r) => r.key == key);

  /// The Reader codes of Noted's own that still work, by their label.
  Set<String> get liveReaders => {
    for (final c in access.store.codes())
      if (!c.isRevoked && isLocalReaderAlias(c.label)) c.label,
  };

  /// The saved names of Noted's own.
  Set<String> get readerNames => {
    for (final a in access.aliases!.read().aliases)
      if (isLocalReaderAlias(a.name)) a.name,
  };

  Future<void> allow(List<String> keys, {LocalGrantFallback? fallback, String? phrase}) async {
    await ai.refresh();
    expect(
      await ai.save({
        for (final k in keys) k: LocalChoice(permission: LocalGrantPermission.read, fallback: fallback, phrase: phrase),
      }),
      isNull,
    );
  }

  Future<void> close() async {
    ai.dispose();
    access.dispose();
    await world.close();
  }
}

/// The app's AI codes, with a failure at issuing, approving or revoking one.
class BreakableAccess extends AiAccessService {
  BreakableAccess(Directory data, this.names) : super(dataFolder: data, aliasStore: names);

  final BreakableAliases names;
  bool failIssue = false;
  bool failRevoke = false;

  /// Runs with each new code before it is saved and approved.
  void Function(String id)? onIssued;

  /// Runs before a code is revoked.
  void Function()? onRevoke;

  @override
  Future<String> issue(
    AiCodeTarget target, {
    required AiCodeRole role,
    required String label,
    DateTime? expires,
  }) async {
    if (failIssue) throw const AiAccessException('issue failed');
    final code = await super.issue(target, role: role, label: label, expires: expires);
    onIssued?.call(parseAiToken(code)!.id);
    return code;
  }

  @override
  Future<void> revoke(String codeId) async {
    onRevoke?.call();
    if (failRevoke) throw const AiAccessException('revoke failed');
    await super.revoke(codeId);
  }
}

/// A store of names whose saves fail while [fail] is set.
class BreakableAliases extends AiAliasStore {
  BreakableAliases(super.dir);

  bool fail = false;

  @override
  AiAliasSave save(String name, String code, {String? replacesCodeId}) =>
      fail ? AiAliasSave.busy : super.save(name, code, replacesCodeId: replacesCodeId);
}
