// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted/src/ai/local_ai_service.dart';
import 'package:noted/src/ai/local_server.dart';
import 'package:noted/src/notebook.dart' show BinderSection;
import 'package:noted_core/noted_core.dart';

import 'alias_world.dart';

/// An [AliasWorld] with a second binder and the local AI setup over it, with a
/// failure to switch on at each step. All of it in scratch folders.
class LocalAiWorld {
  LocalAiWorld._(this.world, this.second) {
    access = BreakableAccess(world.data, BreakableAliases(world.aliasDir));
    grants = RacedGrants(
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
  late final RacedGrants grants;
  late LocalAiService ai;

  bool mayRestrict = true;
  void Function(String step)? onStep;

  /// Runs while a key is made.
  void Function()? onDerive;

  /// How many keys were derived.
  int derived = 0;

  /// The service, over other [binders] than the notebook's when given.
  LocalAiService service({
    List<BinderSection> Function()? binders,
    String? Function(String binderPath)? inboxProblem,
  }) => LocalAiService(
    inboxProblem: inboxProblem,
    access: access,
    grants: grants,
    binders: binders ?? () => world.nb.binders,
    derive: derive,
    findServer: () async => (state: LocalServerState.missing, path: null),
  );

  Future<Uint8List> derive(String phrase, String salt) async {
    derived++;
    onDerive?.call();
    return deriveProjectKey(phrase, salt, iterations: 1);
  }

  File get file => grants.file;
  List<LocalGrant> get onDisk => grants.read().grants?.grants ?? const [];
  LocalBinderRow row(String key) => ai.rows.singleWhere((r) => r.key == key);

  /// The Reader codes of Noted's own that still work, by the name each is saved
  /// under, or by id when it has none.
  Set<String> get liveReaders {
    final names = {for (final a in access.aliases!.read().aliases) a.codeId: a.name};
    return {
      for (final c in access.store.codes())
        if (!c.isRevoked && c.label == localReaderLabel) names[c.id] ?? c.id,
    };
  }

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

/// The grants file, with what another window does right after a publication, when
/// its lock is free again.
class RacedGrants extends LocalGrantStore {
  RacedGrants(super.dir, {super.restrict, super.restrictFolder, super.onStep});

  void Function(int publication)? onPublished;
  int _publications = 0;

  @override
  LocalGrantSave publish(List<LocalGrant> grants, {required String salt, required String? replaces}) {
    final r = super.publish(grants, salt: salt, replaces: replaces);
    onPublished?.call(++_publications);
    return r;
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
    Map<String, Object?> extra = const {},
  }) async {
    if (failIssue) throw const AiAccessException('issue failed');
    final code = await super.issue(target, role: role, label: label, expires: expires, extra: extra);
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

  /// The text of the last code saved.
  String? lastCode;

  @override
  AiAliasSave save(String name, String code, {String? replacesCodeId}) {
    if (fail) return AiAliasSave.busy;
    lastCode = code;
    return super.save(name, code, replacesCodeId: replacesCodeId);
  }
}
