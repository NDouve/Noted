// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';

import 'support/gate_store.dart';
import 'support/notebook_folder.dart';

// A steward's reading of page files never holds a page open while a save of
// this notebook replaces it (errno 32 on Windows made the save fail), and a
// save waits for a reading under way: the gate is two-way.

void main() {
  late Directory root;
  late Directory data;
  late Notebook nb;
  late AiAccessService service;
  late String binderPath;
  late String page;
  final gates = <GateStore>[];

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_steward_reads');
    data = await Directory('${root.path}/data').create();
    service = AiAccessService(dataFolder: data);
    gates.clear();
    nb = Notebook(
      PageStore(Directory('${data.path}/pages')..createSync(recursive: true)),
      buildModules(aiAccess: service),
      saveDelay: Duration.zero,
      storeFactory: (d) {
        final g = GateStore(d);
        gates.add(g);
        return g;
      },
      bindersFile: File('${data.path}/binders.json'),
      aiAccess: service,
    );
    nb.aiApprover = (r) async => true;
    await nb.load();
    final folder = await Directory('${root.path}/Work').create();
    binderPath = (await nb.addBinder(folder.path)).path;
    await nb.setBinderAiAccess(binderPath, AiAccess.open);
    page = await nb.createPage(binderPath: binderPath);
    await nb.open(page);
    await nb.connectBinderSteward(binderPath, 'A');
    await settleNotebooks(notebooks: [nb]);
  });
  tearDown(() async {
    NotebookSteward.stewardPageReadHookForTest = null;
    await nb.flush();
    nb.dispose();
    service.dispose();
    await deleteTestFolder(root);
  });

  test('a reading that starts during a page save waits for it, and the save lands', () async {
    final phases = <String>[];
    final arrived = Completer<void>();
    NotebookSteward.stewardPageReadHookForTest = (phase) {
      phases.add(phase);
      if (!arrived.isCompleted) arrived.complete();
      return null;
    };
    Future<StewardView?>? reading;
    var readersAtRename = -1;
    // In the save job, right before its replace: a reading starts.
    for (final g in gates) {
      g.beforeReplaceOnce = () async {
        // As a timer or a link would start it: outside the save chain's job.
        reading = Zone.root.run(() => nb.stewardView(binderPath, settle: false));
        await arrived.future;
        readersAtRename = nb.stewardPageReadersForTest;
      };
    }
    final before = nb.current!.page.nodes.whereType<BoxRecord>().length;
    nb.current!.insertBox(createBox(nb.modules.codecs.codecFor('noted.note')!, const Bounds(40, 40, 200, 40)));
    await nb.flush();
    expect(reading, isNotNull, reason: 'the save ran its replace');
    expect(phases.first, 'waiting', reason: 'the reading waited for the save, not the other way round');
    expect(readersAtRename, 0, reason: 'no page file was open for the steward while the save replaced it');
    await reading;
    expect(phases, contains('reading'), reason: 'and then it read');
    final saved = readPage(File('$binderPath/$page.canvas').readAsStringSync());
    expect(saved.nodes.whereType<BoxRecord>().length, before + 1, reason: 'the save landed');
  });

  test('a save queued while a reading is under way waits for it', () async {
    final held = Completer<void>();
    final release = Completer<void>();
    final saveWaits = Completer<void>();
    NotebookSteward.stewardPageReadHookForTest = (phase) {
      if (phase == 'reading' && !held.isCompleted) {
        held.complete();
        return release.future;
      }
      if (phase == 'save waiting' && !saveWaits.isCompleted) saveWaits.complete();
      return null;
    };
    final reading = Zone.root.run(() => nb.stewardView(binderPath, settle: false));
    await held.future;
    expect(nb.stewardPageReadersForTest, 1);
    var replaced = false;
    for (final g in gates) {
      g.beforeReplaceOnce = () async => replaced = true;
    }
    nb.current!.insertBox(createBox(nb.modules.codecs.codecFor('noted.note')!, const Bounds(40, 40, 200, 40)));
    final flushing = nb.flush();
    await saveWaits.future;
    expect(replaced, isFalse, reason: 'the save waits for the reading under way');
    release.complete();
    await reading;
    await flushing;
    expect(replaced, isTrue, reason: 'and then lands');
  });
}
