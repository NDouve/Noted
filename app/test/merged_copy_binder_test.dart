// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The merged-copy mark in a binder folder (0183, run 2026-12-14-02, task 6):
// the entry of a merged conflict copy is re-checked, never replayed, after a
// restart; a hold or an absence of the folder never lets a read retire it, and
// the wait starts again whenever the folder is usable again (`_usableAgain`).
// The tests run on a fake clock: the re-check is due `copyRetireAfter` (an hour)
// after the start or after the folder became usable.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/recovery_store.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';

Map<String, Object?> _doc(String text) => {
  'document': {
    'type': 'page',
    'children': [
      {
        'type': 'paragraph',
        'data': {
          'delta': [
            {'insert': text},
          ],
        },
      },
    ],
  },
};

// Fails the settings read while [locked], as another program holding the file.
class _Hooks {
  bool locked = false;

  Future<void> call(String point, String path) async {
    if (point == 'settings-read' && locked) throw FileSystemException('locked by another program', path);
  }
}

void main() {
  final sep = Platform.pathSeparator;
  late Directory root;
  late Directory pages;
  late Directory folder;
  late Directory rec;
  late Notebook nb;
  late ModuleRegistry modules;
  late String pageId;
  late String standalone;
  late BoxRecord extra;
  late String copy;
  var clock = DateTime(2026, 12, 14, 12);
  final otherBinder = Binder.create(title: 'Other', color: binderPalette[2]);

  File binderFile() => File('${folder.path}$sep$binderFileName');
  File pageFile(String id) => File('${folder.path}$sep$id.canvas');
  NotedPage onDisk() => readPage(pageFile(pageId).readAsStringSync());

  Notebook make({_Hooks? hooks}) {
    final n = Notebook(
      PageStore(pages),
      modules,
      saveDelay: const Duration(hours: 1),
      bindersFile: File('${root.path}${sep}binders.json'),
      recoveryDirectory: rec,
      copyRetireAfter: const Duration(hours: 1),
      folderCheckInterval: Duration.zero,
      binderRecheckDelay: const Duration(hours: 1),
      backoffFirst: const Duration(hours: 1),
      settingsRetryFirst: const Duration(hours: 1),
    );
    n.now = () => clock;
    if (hooks != null) n.binderHook = hooks.call;
    return n;
  }

  BoxRecord noteBox(String text, {Bounds at = const Bounds(10, 10, 200, 40)}) {
    final codec = modules.codecs.codecFor('noted.note')!;
    return commitBox(createBox(codec, at), codec, codec.decode(_doc(text), 1));
  }

  Future<List<RecoveryEntry>> entries() async => (await nb.recoveryStoreForTest!.list()).entries;

  // A binder with a page, the page closed, a conflict copy of it merged: the
  // entry of the merged copy is on disk and marked.
  Future<void> start() async {
    root = await Directory.systemTemp.createTemp('noted_copy_mark');
    pages = await Directory('${root.path}${sep}pages').create();
    folder = await Directory('${root.path}${sep}Work').create();
    rec = Directory('${root.path}${sep}recovery');
    modules = buildModules();
    clock = DateTime(2026, 12, 14, 12);
    nb = make();
    await nb.load();
    standalone = nb.currentId!;
    final s = await nb.addBinder(folder.path);
    pageId = await nb.createPage(binderPath: s.path);
    await nb.flush();
    await nb.open(standalone); // the page is closed
    extra = noteBox('from the copy', at: const Bounds(400, 10, 200, 40));
    copy = '${folder.path}$sep$pageId-DESKTOP-ABC.canvas';
    File(copy).writeAsStringSync(writePage(onDisk().insertNode(extra)));
    await nb.checkFile(copy);
    expect(File(copy).existsSync(), isFalse, reason: 'the copy was merged and deleted');
    expect(onDisk().node(extra.id), isNotNull);
    expect(await entries(), hasLength(1));
    expect((await entries()).single.consumed, isNotNull, reason: 'the entry carries the mark');
  }

  tearDown(() async {
    nb.binderHook = null;
    nb.syncHook = null;
    await nb.flush();
    nb.dispose();
    await deleteTestFolder(root);
  });

  // Dispose the app and start a new one over the same folders (a quit, or a crash).
  Future<void> restart({_Hooks? hooks}) async {
    nb.binderHook = null;
    nb.dispose();
    nb = make(hooks: hooks);
    await nb.load();
  }

  // Makes the re-check due, and runs one pass at the folder.
  Future<void> due() async {
    clock = clock.add(const Duration(hours: 2));
    await nb.recoverNowForTest();
  }

  Future<void> hold() async {
    binderFile().writeAsStringSync(otherBinder.write());
    await nb.checkBinderFile(binderFile().path);
    await nb.afterHoldForTest(folder.path);
  }

  test('(m) a normal quit with the folder held by another binder\'s file: after the start and the hold clearing, the page stays deleted and the entry is never a kept edit', () async {
    await start();
    final original = binderFile().readAsStringSync();
    await nb.delete(pageId);
    expect(pageFile(pageId).existsSync(), isFalse);
    await hold();
    await nb.discardPendingDelete(); // the quit lets the delete go
    expect(await entries(), hasLength(1), reason: 'a held folder\'s entry waits');
    await restart();
    expect(nb.consumedCopiesForTest, hasLength(1), reason: 'the new start adopted the mark');
    expect((await nb.pendingRecovery()).entries, isEmpty, reason: 'never a kept edit');
    // The hold clears after the start.
    binderFile().writeAsStringSync(original);
    await nb.checkBinderFile(binderFile().path);
    await nb.afterHoldForTest(folder.path);
    expect(pageFile(pageId).existsSync(), isFalse, reason: 'nothing recreated the page');
    expect((await nb.pendingRecovery()).entries, isEmpty);
    await due();
    expect(pageFile(pageId).existsSync(), isFalse, reason: 'the page stays deleted');
    expect(await entries(), isEmpty);
  });

  test('(p) the hold clears after copyRetireAfter: the first re-check after the clear does not retire; it retires one copyRetireAfter later', () async {
    await start();
    final original = binderFile().readAsStringSync();
    await hold();
    clock = clock.add(const Duration(hours: 2)); // the wait is over while the folder is held
    binderFile().writeAsStringSync(original);
    await nb.checkBinderFile(binderFile().path);
    await nb.afterHoldForTest(folder.path);
    await nb.recoverNowForTest();
    expect(await entries(), hasLength(1), reason: 'the wait started again when the folder became usable');
    await due();
    expect(await entries(), isEmpty, reason: 'retired one wait later');
    expect(onDisk().node(extra.id), isNotNull);
  });

  test('(s) the binder renamed elsewhere, its binder file there before its page: the moved entry waits again, and retires one wait later (R-5)', () async {
    await start();
    final renamed = Directory('${root.path}${sep}Work2');
    final away = File('${root.path}${sep}page-away.canvas');
    pageFile(pageId).copySync(away.path);
    folder.renameSync(renamed.path);
    File('${renamed.path}$sep$pageId.canvas').deleteSync(); // the page has not arrived yet
    clock = clock.add(const Duration(hours: 2)); // the wait is over while the binder is missing
    await nb.checkFolders();
    await nb.discoverBinders();
    await nb.recoverNowForTest();
    await nb.recoverNowForTest(); // a second pass: an entry whose old wait ran out would be decided now
    await nb.recoverNowForTest();
    expect(nb.binders.single.path, renamed.path, reason: 'the renamed binder was followed');
    expect((await entries()).where((e) => e.folder.endsWith('Work2')), hasLength(1), reason: 'the wait started again at the move: no retire on an absent page');
    away.copySync('${renamed.path}$sep$pageId.canvas'); // the page arrives
    await nb.checkFile('${renamed.path}$sep$pageId.canvas');
    await due();
    expect(await entries(), isEmpty, reason: 'retired one wait later');
    expect(readPage(File('${renamed.path}$sep$pageId.canvas').readAsStringSync()).node(extra.id), isNotNull);
  });

  group('(q) a folder that was away and is back', () {
    test('through _reopenBinder: the first re-check after it does not retire; it retires one wait later', () async {
      await start();
      final original = binderFile().readAsStringSync();
      binderFile().deleteSync();
      await nb.checkBinderFile(binderFile().path);
      clock = clock.add(const Duration(hours: 2));
      binderFile().writeAsStringSync(original);
      await nb.reopenForTest(folder.path);
      await nb.recoverNowForTest();
      expect(await entries(), hasLength(1), reason: 'the wait started again when the binder was back');
      await due();
      expect(await entries(), isEmpty);
    });

    test('through the settings restore: the same', () async {
      await start();
      nb.dispose();
      final hooks = _Hooks()..locked = true;
      nb = make(hooks: hooks);
      await nb.load(); // the settings file can't be read: no binder is listed yet
      expect(nb.binders, isEmpty);
      expect(nb.consumedCopiesForTest, hasLength(1), reason: 'the entry\'s mark is adopted all the same');
      clock = clock.add(const Duration(hours: 2));
      hooks.locked = false;
      expect(await nb.retrySettings(), isTrue);
      expect(nb.binders, hasLength(1));
      await nb.recoverNowForTest();
      expect(await entries(), hasLength(1), reason: 'the wait started again when the binder was restored');
      await due();
      expect(await entries(), isEmpty);
    });
  });

  test('(q) the binder folder itself gone and back (_binderBack): the first re-check after it does not retire; it retires one wait later', () async {
    await start();
    final away = Directory('${root.path}${sep}Work-away');
    folder.renameSync(away.path);
    await nb.checkFolders();
    clock = clock.add(const Duration(hours: 2)); // the wait is over while the folder is away
    away.renameSync(folder.path);
    await nb.checkFolders();
    await nb.recoverNowForTest();
    expect(await entries(), hasLength(1), reason: 'the wait started again when the folder was back');
    await due();
    expect(await entries(), isEmpty, reason: 'retired one wait later');
    expect(onDisk().node(extra.id), isNotNull);
  });

  test('(r) the binder file missing at quit, and back after the start: the page stays deleted', () async {
    await start();
    final original = binderFile().readAsStringSync();
    await nb.delete(pageId);
    binderFile().deleteSync();
    await nb.checkBinderFile(binderFile().path);
    await nb.discardPendingDelete();
    expect(await entries(), hasLength(1));
    await restart();
    binderFile().writeAsStringSync(original);
    await nb.checkBinderFile(binderFile().path);
    await nb.afterHoldForTest(folder.path);
    await due();
    expect(pageFile(pageId).existsSync(), isFalse);
    expect(await entries(), isEmpty);
  });
}
