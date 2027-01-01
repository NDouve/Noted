// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';
import 'support/notebook_folder.dart';
import 'support/user_move.dart';

// A Retry of a load that failed after the binder list was settled: the lists
// are rebuilt, so nothing may be written from them and no AI write may run
// until that load succeeds.
// A store whose new-page writes fail while [failWrite] is set.
class _ReadStore extends PageStore {
  _ReadStore(super.directory);

  bool failWrite = false;

  @override
  Future<bool> saveNewText(NotedPage page, String text, {Future<void> Function()? beforePublish, void Function(FileStamp?)? onPublishStamp, String? at, bool Function()? stillAllowed, CoordinationCheck? expect,}) async {
    if (failWrite) throw const FileSystemException('late failure');
    return super.saveNewText(page, text, beforePublish: beforePublish, onPublishStamp: onPublishStamp, at: at, stillAllowed: stillAllowed, expect: expect);
  }
}

void main() {
  late Directory dir;
  late File listFile;
  late String binderPath;

  Notebook make([PageStore? store]) => Notebook(
    store ?? PageStore(Directory('${dir.path}/pages')..createSync()),
    buildModules(),
    saveDelay: Duration.zero,
    bindersFile: listFile,
    settingsRetryFirst: const Duration(hours: 1),
  );

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('noted_retry_settings');
    listFile = File('${dir.path}/binders.json');
    binderPath = (await Directory('${dir.path}/b1').create()).path;
    final first = make();
    await first.load();
    await first.addBinder(Directory(binderPath).path);
    await first.flush();
    first.dispose();
    expect(listFile.readAsStringSync(), contains('b1'));
  });

  tearDown(() => deleteTestFolder(dir));

  // A second launch whose first load fails when it makes the first page of an empty
  // notebook: after the list is settled and the folder timer has started.
  Future<Notebook> failedLaunch() async {
    for (final e in Directory('${dir.path}/pages').listSync()) {
      if (e is File) await userDelete(e);
    }
    final store = _ReadStore(Directory('${dir.path}/pages'))..failWrite = true;
    final nb = make(store);
    addTearDown(nb.dispose);
    await nb.loadChecked();
    expect(nb.loadError, isNotNull);
    // Held until a load succeeds, though the list had been settled.
    expect(nb.settingsHoldForTest, 'pending');
    store.failWrite = false;
    return nb;
  }

  test('a settings save during the Retry reload writes nothing', () async {
    final nb = await failedLaunch();
    final before = listFile.readAsStringSync();
    String? during;
    nb.binderHook = (point, path) async {
      if (point != 'load-open') return;
      // The lists are empty here.
      await nb.saveSettingsForTest();
      during = listFile.readAsStringSync();
    };
    await nb.loadChecked();
    expect(nb.loadError, isNull);
    expect(during, before, reason: 'binders.json was rewritten from half-empty lists');
    expect(listFile.readAsStringSync(), before);
    expect(listFile.readAsStringSync(), contains('b1'));
  });

  // R-1: the hold lasts until the whole load succeeded. A binder change, a
  // discovery pass and a direct save, tried while a late step stalls, write
  // nothing and are refused as held.
  Future<void> attemptsWhileHeld(Notebook nb) async {
    expect(nb.settingsHoldForTest, 'pending');
    final before = listFile.readAsBytesSync();
    final other = Directory('${dir.path}/b2')..createSync();
    await expectLater(nb.addBinder(other.path), throwsA(isA<NotebookException>()));
    await expectLater(nb.createBinder(), throwsA(isA<NotebookException>()));
    await expectLater(nb.removeBinder(binderPath), throwsA(isA<NotebookException>()));
    await nb.discoverBinders();
    await nb.discoveryIdle;
    await nb.saveSettingsForTest();
    expect(listFile.readAsBytesSync(), before, reason: 'binders.json written while the load is unfinished');
    expect(nb.settingsHoldForTest, 'pending');
  }

  for (final point in ['load-recover', 'load-first-page']) {
    test('a stall at $point keeps the settings held until it ends', () async {
      final nb = make();
      addTearDown(nb.dispose);
      final inside = Completer<void>();
      final release = Completer<void>();
      nb.binderHook = (p, path) async {
        if (p != point) return;
        inside.complete();
        await release.future;
      };
      final loading = nb.loadChecked();
      await inside.future;
      await attemptsWhileHeld(nb);
      release.complete();
      await loading;
      expect(nb.loadError, isNull);
      expect(nb.settingsHoldForTest, isNull);
      final b2 = Directory('${dir.path}/b2')..createSync();
      await nb.addBinder(b2.path);
      await nb.flush();
      expect(listFile.readAsStringSync(), contains('b2'));
    });

    test('a timed-out load stalled at $point releases the hold when it finishes', () async {
      final nb = make();
      addTearDown(nb.dispose);
      final release = Completer<void>();
      nb.binderHook = (p, path) async {
        if (p == point) await release.future;
      };
      await nb.loadChecked(timeout: const Duration(milliseconds: 50));
      expect(nb.loadError, isNotNull);
      await attemptsWhileHeld(nb);
      release.complete();
      await nb.loadSucceeded;
      expect(nb.settingsHoldForTest, isNull);
    });

    test('a failure at $point keeps the hold; Retry succeeds and releases it', () async {
      final nb = make();
      addTearDown(nb.dispose);
      var fail = true;
      nb.binderHook = (p, path) async {
        if (p != point || !fail) return;
        // Just before the step fails: the old code had released the hold here.
        await attemptsWhileHeld(nb);
        throw const FileSystemException('late failure');
      };
      await nb.loadChecked();
      expect(nb.loadError, isNotNull);
      await attemptsWhileHeld(nb);
      fail = false;
      await nb.loadChecked();
      expect(nb.loadError, isNull);
      expect(nb.settingsHoldForTest, isNull);
      final b2 = Directory('${dir.path}/b2')..createSync();
      await nb.addBinder(b2.path);
      await nb.flush();
      expect(listFile.readAsStringSync(), contains('b2'));
    });
  }

  test('a binder id changed on disk during the stall is not adopted: the id stays and the folder is read-only', () async {
    final nb = make();
    addTearDown(nb.dispose);
    final inside = Completer<void>();
    final release = Completer<void>();
    nb.binderHook = (p, path) async {
      if (p != 'load-first-page') return;
      inside.complete();
      await release.future;
    };
    final loading = nb.loadChecked();
    await inside.future;
    final binderFile = File('$binderPath/$binderFileName');
    final text = binderFile.readAsStringSync();
    final id = RegExp(r'"binderId"\s*:\s*"([^"]+)"').firstMatch(text)!.group(1)!;
    expect(listFile.readAsStringSync(), contains(id));
    binderFile.writeAsStringSync(text.replaceFirst(id, 'changed-id-1'));
    await nb.checkBinderFile(binderFile.path);
    // Held: nothing is written yet.
    expect(listFile.readAsStringSync(), isNot(contains('changed-id-1')));
    release.complete();
    await loading;
    await nb.flush();
    expect(nb.settingsHoldForTest, isNull);
    // Another binder's file is never adopted (I): the recorded id stays.
    expect(listFile.readAsStringSync(), isNot(contains('changed-id-1')));
    expect(listFile.readAsStringSync(), contains(id));
    expect(nb.binders.single.other?.id, 'changed-id-1');
  });

  test('an AI write waits for the Retry reload, then goes ahead', () async {
    final nb = await failedLaunch();
    final inside = Completer<void>();
    final release = Completer<void>();
    nb.binderHook = (point, path) async {
      if (point != 'load-open') return;
      inside.complete();
      await release.future;
    };
    final retry = nb.loadChecked();
    await inside.future;
    // The lists are being rebuilt: not loaded, though the failed load had ended.
    expect(await nb.aiWaitLoaded(const Duration(milliseconds: 100)), isFalse);
    release.complete();
    await retry;
    expect(nb.loadError, isNull);
    expect(await nb.aiWaitLoaded(const Duration(milliseconds: 100)), isTrue);
  });
}
