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
import 'support/user_move.dart';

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

  group('(q) a folder that was away and is back', () {
    test('through _reopenBinder: the first re-check after it does not retire; it retires one wait later', () async {
      await start();
      final original = binderFile().readAsStringSync();
      await userDelete(binderFile());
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
    final away = Directory(awayFrom(folder.path)); // not beside it, where it would be found again (0280)
    await userMove(folder, away.path);
    await nb.checkFolders();
    clock = clock.add(const Duration(hours: 2)); // the wait is over while the folder is away
    await userMove(away, folder.path);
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
    await userDelete(binderFile());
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

  // The user deletes the merged copy's box from the page, now in [pages], and
  // closes it; then the re-check is due.
  Future<void> deleteExtraThenDue() async {
    final file = File('${pages.path}$sep$pageId.canvas');
    await nb.open(pageId);
    nb.current!.delete(extra.id);
    await nb.flush();
    await nb.open(standalone);
    expect(readPage(file.readAsStringSync()).node(extra.id), isNull);
    await due();
    expect((await nb.pendingRecovery()).entries, isEmpty, reason: 'never a kept edit');
    expect(readPage(file.readAsStringSync()).node(extra.id), isNull, reason: 'the box stays deleted');
    expect(await entries(), isEmpty);
  }

  test('(s) a crash in a move, then the move again: one entry goes along, and a box deleted since stays deleted', () async {
    await start();
    nb.syncHook = (point, _) async {
      if (point != 'move-rekeyed') return;
      nb.dispose();
      throw StateError('crash before the page moved');
    };
    await expectLater(nb.moveToFolder(pageId, pages.path), throwsA(anything));
    nb = make();
    await nb.load();
    expect(await entries(), hasLength(2), reason: 'the entry and its copy for the new folder');
    expect(await nb.moveToFolder(pageId, pages.path), isTrue);
    final moved = await entries();
    await deleteExtraThenDue();
    expect(moved, hasLength(1), reason: 'the copy that is there is taken, not written again');
  });

  test('(t) two files hold the entry of a merged copy: both retire on its mark, and a box deleted since stays deleted', () async {
    await start();
    expect(await nb.moveToFolder(pageId, pages.path), isTrue);
    final e = (await entries()).single;
    final rec = nb.recoveryStoreForTest!;
    final twin = await rec.write(folder: e.folder, page: e.page, baseText: e.baseText, time: e.time, freshSlot: true, consumed: e.consumed);
    expect(twin.gen, e.gen);
    expect(await entries(), hasLength(2));
    await deleteExtraThenDue();
  });

  test('(u) a crash in a move to a binder, and the copy left there is another binder\'s: it stays, and the page\'s own is written', () async {
    await start();
    final to = (await nb.addBinder((Directory('${root.path}${sep}Second')..createSync()).path)).path;
    nb.syncHook = (point, _) async {
      if (point != 'move-rekeyed') return;
      nb.dispose();
      throw StateError('crash before the page moved');
    };
    await expectLater(nb.moveToLocation(pageId, binderPath: to), throwsA(anything));
    nb = make();
    await nb.load();
    final id = nb.binderIdForTest(to);
    Future<List<RecoveryEntry>> there() async => [for (final e in await entries()) if (e.folder == to) e];
    final left = (await there()).single;
    expect(left.binder, id, reason: 'set-up');
    await nb.recoveryStoreForTest!.transaction((tx) => tx.markBinder(left, otherBinder.id));
    expect((await there()).single.binder, otherBinder.id, reason: 'set-up');
    expect(await nb.moveToLocation(pageId, binderPath: to), isTrue);
    expect({for (final e in await there()) e.binder}, {id, otherBinder.id});
  });

  group('a move that died after its entries were copied, made again', () {
    late Directory there;

    // The app dies once the move has copied the entry, before the page is renamed;
    // it starts again, and the page is at its old place with the entry at both.
    Future<void> crashedMove() async {
      await start();
      there = await Directory('${root.path}${sep}Elsewhere').create();
      final dying = nb;
      dying.syncHook = (point, _) async {
        if (point != 'move-rekeyed') return;
        dying.dispose();
        throw StateError('the app died');
      };
      await expectLater(dying.moveToFolder(pageId, there.path), throwsA(anything));
      nb = make();
      await nb.load();
      expect(pageFile(pageId).existsSync(), isTrue, reason: 'the page was not moved');
      expect(await entries(), hasLength(2), reason: 'the entry and its copy for the new place');
    }

    NotedPage moved() => readPage(File('${there.path}$sep$pageId.canvas').readAsStringSync());

    Future<void> deleteExtra() async {
      await nb.open(pageId);
      nb.current!.delete(extra.id);
      await nb.flush();
      await nb.open(standalone);
    }

    test('the entry is there once, and never a kept edit once it is retired', () async {
      await crashedMove();
      await nb.moveToFolder(pageId, there.path);
      expect(await entries(), hasLength(1), reason: 'the copy of the first move is the copy of the second');
      clock = clock.add(const Duration(hours: 2));
      await nb.recheckConsumedCopiesForTest();
      expect((await nb.pendingRecovery()).entries, isEmpty, reason: 'nothing is left that reads as an edit not saved');
      expect(moved().node(extra.id), isNotNull);
    });

    test('a box of the copy deleted after the second move stays deleted', () async {
      await crashedMove();
      await nb.moveToFolder(pageId, there.path);
      await deleteExtra();
      await due();
      await due();
      expect(moved().node(extra.id), isNull, reason: 'the entry was never replayed');
      expect(await entries(), isEmpty);
    });

    test('a box of the copy deleted between the two moves stays deleted, also after a restart', () async {
      await crashedMove();
      await deleteExtra();
      await nb.moveToFolder(pageId, there.path);
      expect(await entries(), hasLength(1));
      await restart();
      await due();
      await due();
      expect(moved().node(extra.id), isNull, reason: 'the entry was never replayed');
      expect(await entries(), isEmpty);
    });
  });
}
