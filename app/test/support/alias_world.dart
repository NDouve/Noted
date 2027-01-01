// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';

import 'alias_helpers.dart';
import 'notebook_folder.dart';
import 'real_io.dart';

/// A notebook with an AI service whose alias store is a scratch folder beside
/// its data (never the user's), a binder with two pages, and one AI box on the
/// first. Everything is in a temp folder that [close] removes.
class AliasWorld {
  AliasWorld._(
    this.root,
    this.data,
    this.nb,
    this.service,
    this.binderPath,
    this.p1,
    this.p2,
    this.box,
  );

  final Directory root;
  final Directory data;
  Notebook nb;
  AiAccessService service;
  final String binderPath;
  final String p1;
  final String p2;
  final String box;

  /// The alias store's folder: always beside [data].
  Directory get aliasDir => aliasFolderOf(data);

  static Future<AliasWorld> boot({
    AiAliasStore Function(Directory dir)? store,
    PageStore Function(Directory dir)? pages,
    BinderStore Function(Directory dir)? binders,
    String folderName = 'Work',
  }) async {
    final root = await Directory.systemTemp.createTemp('noted_alias_world');
    final data = await Directory('${root.path}/data').create();
    final dir = aliasFolderOf(data);
    final service = AiAccessService(
      dataFolder: data,
      aliasStore: store?.call(dir) ?? AiAliasStore(dir),
      aliasSweepDelay: const Duration(milliseconds: 50),
      aliasSweepRetry: const Duration(milliseconds: 200),
    );
    final nb = _notebook(root, data, service, pages, binders);
    nb.aiApprover = (r) async => true;
    await nb.load();
    final folder = await Directory('${root.path}/$folderName').create();
    final binderPath = (await nb.addBinder(folder.path)).path;
    await nb.setBinderAiAccess(binderPath, AiAccess.open);
    final p1 = await nb.createPage(binderPath: binderPath);
    final p2 = await nb.createPage(binderPath: binderPath);
    await nb.open(p1);
    final codec = nb.modules.codecs.codecFor(aiBoxTypeId)!;
    nb.current!.insertBox(
      createBox(codec, const Bounds(40, 40, 300, 100)).withId('ai1'),
    );
    await nb.flush();
    File('${data.path}/noted-running.lock').writeAsStringSync('');
    final world = AliasWorld._(root, data, nb, service, binderPath, p1, p2, 'ai1');
    await world.settleSweeps();
    return world;
  }

  static Notebook _notebook(
    Directory root,
    Directory data,
    AiAccessService service, [
    PageStore Function(Directory dir)? pages,
    BinderStore Function(Directory dir)? binders,
  ]) => Notebook(
    PageStore(Directory('${data.path}/pages')..createSync(recursive: true)),
    buildModules(aiAccess: service),
    saveDelay: Duration.zero,
    storeFactory: pages ?? PageStore.new,
    binderStoreFactory: binders ?? BinderStore.new,
    bindersFile: File('${data.path}/binders.json'),
    aiAccess: service,
    recoveryDirectory: Directory('${root.path}/recovery'),
  );

  /// The app closed and started again over the same folders: a new service, with
  /// started polling before the notebook loads, as the app does, and a new
  /// notebook that has the first page open.
  Future<void> restart() async {
    await nb.flush();
    nb.dispose();
    service.dispose();
    service = AiAccessService(
      dataFolder: data,
      aliasFolder: aliasDir,
      aliasSweepDelay: const Duration(milliseconds: 50),
      aliasSweepRetry: const Duration(milliseconds: 200),
    );
    nb = _notebook(root, data, service);
    nb.aiApprover = (r) async => true;
    // As the app does: the service polls (and sweeps) before the notebook loads.
    service.startPolling(const Duration(hours: 1));
    await nb.load();
    await nb.open(p1);
  }

  /// Waits until the sweeps the start asked for have run and none is waiting, so
  /// a test that changes files next does not race one.
  Future<void> settleSweeps() => realIoUntil(
    () => !service.aliasSweepPending && !service.aliasSweepRunning,
    'the requested sweeps to finish',
  );

  /// A Writer code for [box] saved under [alias], as the dialog does.
  Future<String> issueWithAlias(
    String alias, {
    AiCodeRole role = AiCodeRole.writer,
    DateTime? expires,
  }) async {
    final token = await service.connect(
      box,
      role: role,
      label: alias,
      expires: expires,
    );
    expect(service.aliases!.save(alias, token), AiAliasSave.saved);
    return token;
  }

  /// A steward code for the binder, connected as the steward tests do.
  Future<String> stewardCode(String label) async {
    final token = await nb.connectBinderSteward(binderPath, label);
    final r = await nb.handleAiLink(
      AiLinkSteward(
        code: token,
        session: 's',
        app: 'Test',
        stewardOp: 'steward_info',
        args: const {},
      ),
    );
    expect(r.ok, isTrue, reason: '$r');
    await nb.flush();
    return token;
  }

  Set<String> aliasNames() => {
    for (final a in service.aliases!.read().aliases) a.name,
  };

  /// The page file of [page] as text.
  String pageText(String page) =>
      File('$binderPath/$page.canvas').readAsStringSync();

  Future<void> close() async {
    await nb.flush();
    nb.dispose();
    service.dispose();
    await deleteTestFolder(root);
  }
}
