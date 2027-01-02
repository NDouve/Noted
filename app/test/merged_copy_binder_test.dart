// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The merged-copy mark in a binder folder (0183, run 2026-12-14-02, task 6):
// the entry of a merged conflict copy is re-checked, never replayed, after a
// restart; a hold or an absence of the folder never lets a read retire it, and
// the wait starts again whenever the folder is usable again (`_usableAgain`).
// The tests run on a fake clock: the re-check is due `copyRetireAfter` (an hour)
// after the start or after the folder became usable.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/recovery_store.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';
import 'support/same_path.dart';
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
    Future<List<RecoveryEntry>> there() async => [for (final e in await entries()) if (samePath(e.folder, to)) e];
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
    // [toBinder]: the new place is a binder's folder.
    Future<void> crashedMove({bool toBinder = false}) async {
      await start();
      there = await Directory('${root.path}${sep}Elsewhere').create();
      final binder = toBinder ? (await nb.addBinder(there.path)).path : null;
      final dying = nb;
      dying.syncHook = (point, _) async {
        if (point != 'move-rekeyed') return;
        dying.dispose();
        throw StateError('the app died');
      };
      await expectLater(binder == null ? dying.moveToFolder(pageId, there.path) : dying.moveToLocation(pageId, binderPath: binder), throwsA(anything));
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

    test('a box of the copy deleted whose mark is not on disk yet: the old entry still goes with the move', () async {
      await start();
      there = await Directory('${root.path}${sep}Elsewhere').create();
      final store = nb.recoveryStoreForTest!;
      store.hook = (point) async {
        if (point == 'mark-landed') throw const FileSystemException('busy');
      };
      await deleteExtra();
      store.hook = null;
      expect((await entries()).single.consumed!.deleted, isEmpty, reason: 'set-up: the mark was not written');
      await nb.moveToFolder(pageId, there.path);
      expect([for (final e in await entries()) e.folder.split(sep).last], ['Elsewhere']);
      expect((await entries()).single.consumed!.deleted, [extra.id]);
    });

    // The binder that the broken-off move was for has left its folder, and another
    // one is in it: the copy that move left is of the first. Its path.
    Future<String> otherThere() async {
      await crashedMove(toBinder: true);
      final first = nb.binders.firstWhere((s) => s.path.endsWith('Elsewhere'));
      final left = (await entries()).singleWhere((e) => e.folder.endsWith('Elsewhere'));
      expect(left.binder, first.binder!.id, reason: 'set-up');
      await nb.removeBinder(first.path);
      await userMove(there, '${root.path}${sep}Moved');
      await there.create();
      File('${there.path}$sep$binderFileName').writeAsStringSync(otherBinder.write());
      await nb.addBinder(there.path);
      expect(await entries(), hasLength(2), reason: 'set-up');
      return left.file.path;
    }

    test('another binder is at the new place now, and the move is refused: the first one\'s copy stays', () async {
      final left = await otherThere();
      final text = File(left).readAsStringSync(), at = nb.binders.firstWhere((s) => s.binder?.id == otherBinder.id).path;
      nb.syncHook = (point, _) async {
        if (point == 'move-rekeyed') throw const FileSystemException('refused');
      };
      await expectLater(nb.moveToLocation(pageId, binderPath: at), throwsA(anything));
      nb.syncHook = null;
      expect(pageFile(pageId).existsSync(), isTrue, reason: 'set-up: nothing was moved');
      expect(File(left).existsSync(), isTrue);
      expect(File(left).readAsStringSync(), text);
      expect([for (final e in await entries()) e.folder.split(sep).last], unorderedEquals(['Work', 'Elsewhere']), reason: 'its own copy went');
    });

    test('another binder is at the new place now, and gets the page: the first one\'s copy stays, also once the page has its own', () async {
      final left = await otherThere();
      final text = File(left).readAsStringSync(), at = nb.binders.firstWhere((s) => s.binder?.id == otherBinder.id).path;
      await nb.moveToLocation(pageId, binderPath: at);
      expect({for (final e in await entries()) e.key}, hasLength(2), reason: 'one key, and a mark of the one would be looked up for the other');
      expect([for (final e in await entries()) e.binder], unorderedEquals([nb.binders.firstWhere((s) => s.path == at).binder!.id, (jsonDecode(text) as Map)['binder']]));
      await due();
      await due();
      expect([for (final e in await entries()) e.file.path], [left], reason: 'the one of the move is retired');
      expect(File(left).readAsStringSync(), text);
      expect(moved().node(extra.id), isNotNull);
    });

    // As [otherThere], and an earlier Noted left a second file with the same key
    // there, of the binder that is there now: first's path, its path, that binder's folder.
    Future<({String first, String own, String at})> twoThere() async {
      final first = await otherThere(), s = nb.binders.firstWhere((s) => s.binder?.id == otherBinder.id);
      final own = '${File(first).parent.path}$sep${first.split(sep).last.replaceFirst('.entry', '_dup2.entry')}';
      final json = jsonDecode(File(first).readAsStringSync()) as Map<String, dynamic>;
      File(own).writeAsStringSync(jsonEncode({...json, 'binder': otherBinder.id}));
      final there = [for (final e in await entries()) if (e.folder.endsWith('Elsewhere')) e];
      expect([for (final e in there) e.file.path], unorderedEquals([first, own]), reason: 'set-up');
      expect({for (final e in there) (e.time, e.baseText, e.pageText)}, hasLength(1), reason: 'set-up: the same edit, kept at the same time');
      return (first: first, own: own, at: s.path);
    }

    test('two files of one key are at the new place, and the move is refused: only the page\'s own goes', () async {
      final two = await twoThere();
      final text = File(two.first).readAsStringSync();
      nb.syncHook = (point, _) async {
        if (point == 'move-rekeyed') throw const FileSystemException('refused');
      };
      await expectLater(nb.moveToLocation(pageId, binderPath: two.at), throwsA(anything));
      nb.syncHook = null;
      expect(File(two.first).existsSync(), isTrue);
      expect(File(two.first).readAsStringSync(), text);
      expect(File(two.own).existsSync(), isFalse);
      expect([for (final e in await entries()) e.folder.split(sep).last], unorderedEquals(['Work', 'Elsewhere']));
    });

    test('two files of one key are at the new place, and the page\'s own goes away before the old entry does: the old one stays', () async {
      final two = await twoThere();
      nb.recoveryStoreForTest!.hook = (point) async {
        if (point == 'delete' && File(two.own).existsSync()) File(two.own).deleteSync();
      };
      await nb.moveToLocation(pageId, binderPath: two.at);
      nb.recoveryStoreForTest!.hook = null;
      expect(File(two.own).existsSync(), isFalse, reason: 'set-up');
      expect([for (final e in await entries()) e.folder.split(sep).last], unorderedEquals(['Work', 'Elsewhere']));
    });

    test('two files of one key, and the one of the page\'s binder landed: the other binder\'s stays', () async {
      final two = await twoThere();
      final text = File(two.first).readAsStringSync(), own = (await entries()).firstWhere((e) => e.file.path == two.own);
      nb.recoveryStoreForTest!.markLanded(own.name, own.ai); // as a save does whose entry could not be deleted
      for (final pass in ['the first pass', 'the second', 'the third']) {
        await due();
        expect(File(two.own).existsSync(), isFalse, reason: 'landed');
        expect(File(two.first).existsSync(), isTrue, reason: 'gone after $pass');
        expect(File(two.first).readAsStringSync(), text);
      }
      await restart();
      await due();
      await due();
      expect(File(two.first).existsSync(), isTrue, reason: 'gone after a restart');
      expect(File(two.first).readAsStringSync(), text);
    });

    test('two files of one key, and a box of the page\'s own is deleted: the mark goes into its own file, also for a restart', () async {
      final two = await twoThere();
      final text = File(two.first).readAsStringSync();
      await nb.moveToLocation(pageId, binderPath: two.at);
      await deleteExtra();
      expect(File(two.first).readAsStringSync(), text, reason: 'the mark went into the other binder\'s file');
      expect((await entries()).singleWhere((e) => e.file.path == two.own).consumed!.deleted, [extra.id]);
      await restart();
      for (var i = 0; i < 3; i++) {
        await due();
      }
      expect(moved().node(extra.id), isNull, reason: 'the entry was never replayed');
      expect([for (final e in await entries()) e.file.path], [two.first]);
      expect(File(two.first).readAsStringSync(), text);
    });

    test('two files of one key, and the page is deleted, the app closed: the other binder\'s stays, also after the next start', () async {
      final two = await twoThere();
      final text = File(two.first).readAsStringSync();
      await nb.moveToLocation(pageId, binderPath: two.at);
      await nb.delete(pageId);
      await nb.discardPendingDelete();
      expect([for (final e in await entries()) e.file.path], [two.first], reason: 'the page\'s own went');
      await restart();
      await due();
      await due();
      expect([for (final e in await entries()) e.file.path], [two.first]);
      expect(File(two.first).readAsStringSync(), text);
    });
  });

  // Binder A with the merged copy's entry is taken out of the list; a copy of its
  // folder, which lists a page of the same id, is opened.
  for (final own in [false, true]) {
    group('the binder is removed, and a copy of its folder ${own ? 'with an id of its own' : 'with the same id'} is opened', () {
      late Directory there;
      late String text;

      File thereFile() => File('${there.path}$sep$pageId.canvas');

      Future<void> copied() async {
        await start();
        final e = (await entries()).single;
        text = e.file.readAsStringSync();
        nb.questioner = (_, _) async => true;
        await nb.removeBinder(folder.path);
        there = await Directory('${root.path}${sep}Copy').create();
        for (final f in folder.listSync().whereType<File>()) {
          f.copySync('${there.path}$sep${f.path.split(sep).last}');
        }
        if (own) File('${there.path}$sep$binderFileName').writeAsStringSync(otherBinder.write());
        await nb.addBinder(there.path);
        expect(nb.binderOfPage(pageId), there.path, reason: 'set-up: the copy lists the page');
        expect((await entries()).single.file.readAsStringSync(), text, reason: 'set-up');
      }

      // The first binder is listed again, and a sync client has put its page back as it
      // was before the merge: the entry is all there is of the copy's box.
      Future<void> firstAgain(String before) async {
        await nb.removeBinder(there.path);
        pageFile(pageId).writeAsStringSync(before);
        await nb.addBinder(folder.path);
        await due();
        await due();
      }

      for (final restarted in [false, true]) {
        test('a box deleted in the copy\'s page is not left out of the first one\'s merge${restarted ? ', also after a restart' : ''}', () async {
          await copied();
          await nb.open(pageId);
          final before = writePage(nb.current!.page.removeNode(extra.id));
          nb.current!.delete(extra.id);
          await nb.flush();
          await nb.open(standalone);
          expect(readPage(thereFile().readAsStringSync()).node(extra.id), isNull, reason: 'set-up');
          expect((await entries()).single.file.readAsStringSync(), text, reason: 'the mark went into the first binder\'s entry');
          if (restarted) await restart();
          await firstAgain(before);
          expect(onDisk().node(extra.id), isNotNull, reason: 'the box of the copy is lost');
        });
      }

      test('a change of the copy\'s page does not start the first one\'s merge again, which a sync client kept undoing', () async {
        await copied();
        await nb.removeBinder(there.path);
        await nb.addBinder(folder.path);
        final before = writePage(onDisk().removeNode(extra.id));
        for (var i = 0; i < 8 && !nb.consumedCopiesForTest.values.single; i++) {
          pageFile(pageId).writeAsStringSync(before);
          await due();
        }
        expect(nb.consumedCopiesForTest.values, [true], reason: 'set-up: no more rounds');
        await nb.removeBinder(folder.path);
        await nb.addBinder(there.path);
        thereFile().writeAsStringSync(before);
        await nb.checkFile(thereFile().path);
        expect(nb.consumedCopiesForTest.values, [true]);
      });
      test('the copy\'s page is deleted and Noted closed: the first one\'s entry stays, and is merged into its page', () async {
        await copied();
        final before = writePage(onDisk().removeNode(extra.id));
        pageFile(pageId).writeAsStringSync(before); // a sync client put it back: only the entry has the box
        await nb.delete(pageId);
        await nb.discardPendingDelete();
        expect(thereFile().existsSync(), isFalse, reason: 'set-up');
        expect([for (final e in await entries()) e.file.readAsStringSync()], [text]);
        await restart();
        await due();
        expect([for (final e in await entries()) e.file.readAsStringSync()], [text]);
        await firstAgain(before);
        expect(onDisk().node(extra.id), isNotNull, reason: 'the box of the copy is lost');
      });
    });
  }

  // The entry goes where its page goes, so the page's own changes count for it there.
  for (final (how, renamed, saved) in [
    ('moved there', false, true),
    ('as its binder\'s folder was renamed', true, true),
    ('as its binder\'s folder was renamed, and the list can\'t be saved', true, false),
  ]) {
    group('the page is in another folder now, $how: its entry is still its own', () {
      late String at;
      Directory block() => Directory('${root.path}${sep}binders.json.tmp');

      NotedPage there() => readPage(File('$at$sep$pageId.canvas').readAsStringSync());

      Future<void> goes() async {
        await start();
        at = '${root.path}${sep}Elsewhere';
        if (!saved) block().createSync();
        if (renamed) {
          await userMove(folder, at);
          await nb.checkFolders();
          expect(nb.binderOfPage(pageId), at, reason: 'set-up: the folder was followed');
        } else {
          await Directory(at).create();
          await nb.moveToFolder(pageId, at);
        }
        expect({for (final e in await entries()) e.folder}, {at, if (!saved) folder.path}, reason: 'set-up: the old one goes once the list is saved');
      }

      // The list can be saved again, and is.
      Future<void> saves() async {
        if (saved) return;
        await deleteTestFolder(block());
        await nb.addBinder((await Directory('${root.path}${sep}Third').create()).path); // saves the list
        await nb.checkFolders();
      }

      test('a box deleted there stays deleted, and the entry goes', () async {
        await goes();
        await nb.open(pageId);
        nb.current!.delete(extra.id);
        await nb.flush();
        await nb.open(standalone);
        await saves();
        expect((await entries()).single.consumed!.deleted, [extra.id]);
        await restart();
        await due();
        await due();
        expect(there().node(extra.id), isNull);
        expect(await entries(), isEmpty);
      });

      test('the page deleted there and Noted closed: the entry goes', () async {
        await goes();
        await nb.delete(pageId);
        await nb.discardPendingDelete();
        await saves();
        await restart();
        await due();
        expect(File('$at$sep$pageId.canvas').existsSync(), isFalse);
        expect(await entries(), isEmpty);
      });
    });
  }

  // Opens the page, deletes the copy's box, and closes it.
  Future<void> deleteBox() async {
    await nb.open(pageId);
    nb.current!.delete(extra.id);
    await nb.flush();
    await nb.open(standalone);
  }

  for (final restarted in [false, true]) {
    test('the page file is moved outside Noted to another listed folder while the merge is still to be checked: a box deleted there stays deleted${restarted ? ', also after a restart' : ''}', () async {
      await start();
      final at = (await Directory('${root.path}${sep}Elsewhere').create()).path;
      await nb.addStandaloneFolder(at);
      final file = File('$at$sep$pageId.canvas');
      await userMove(pageFile(pageId), file.path);
      await nb.filesChanged({pageFile(pageId).path, file.path});
      expect(nb.folderOfPage(pageId), at, reason: 'set-up: the page is listed there');
      expect((await entries()).single.folder, folder.path, reason: 'set-up: its entry is where it was');
      await deleteBox();
      expect((await entries()).single.consumed!.deleted, [extra.id]);
      if (restarted) await restart();
      for (var i = 0; i < 3; i++) {
        await due();
      }
      expect(readPage(file.readAsStringSync()).node(extra.id), isNull, reason: 'the merge brought it back');
      expect(await entries(), isEmpty);
    });
  }

  for (final back in [false, true]) {
    test('the binder folder is renamed twice${back ? ', back to its first name,' : ''} while the list can\'t be saved: a box deleted then stays deleted, and no entry is left', () async {
      await start();
      final block = Directory('${root.path}${sep}binders.json.tmp')..createSync();
      final first = folder.path, mid = '${root.path}${sep}Middle', last = back ? first : '${root.path}${sep}Last';
      for (final (from, to) in [(first, mid), (mid, last)]) {
        await userMove(Directory(from), to);
        await nb.checkFolders();
        expect(nb.binderOfPage(pageId), to, reason: 'set-up: the folder was followed');
      }
      await deleteBox();
      for (final e in await entries()) {
        expect(e.consumed!.deleted, [extra.id], reason: 'not noted in the entry for ${e.folder.split(sep).last}');
      }
      await deleteTestFolder(block);
      await nb.addBinder((await Directory('${root.path}${sep}Third').create()).path); // saves the list
      await nb.checkFolders();
      expect([for (final e in await entries()) e.folder], [last]);
      await restart();
      for (var i = 0; i < 3; i++) {
        await due();
      }
      expect(readPage(File('$last$sep$pageId.canvas').readAsStringSync()).node(extra.id), isNull);
      expect(await entries(), isEmpty);
    });
  }
}
