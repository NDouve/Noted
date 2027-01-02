// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Attachments an Undo couldn't put back survive quit and restart (run
// 2026-12-01-02, task 6, B7/B8, part 1; built in run 2026-12-03-01). Each
// failure here fails before anything moves: a refused move of the set-aside
// folder, so the files stay where they are until the cause clears.

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/attachment_copy.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/recovery_store.dart';
import 'package:noted/src/save_trouble.dart';
import 'package:noted_core/noted_core.dart';

import 'support/busy_retry.dart';
import 'support/notebook_folder.dart';
import 'support/real_io.dart' show Polled, realIoScale;
import 'support/user_move.dart';

class _Refuser implements StorageCoordinator {
  _Refuser(this.refuse);

  bool Function(CoordinatedWrite write) refuse;

  @override
  Future<T> coordinate<T>(CoordinatedWrite write, Future<T> Function() body) {
    if (refuse(write)) throw StorageBusy(StorageBusyReason.coordination, const []);
    return body();
  }
}

// A store whose page write (an Undo's) can be made to fail.
class _Store extends PageStore {
  _Store(super.directory);

  bool failNew = false;

  @override
  Future<bool> saveNew(
    NotedPage page, {
    Future<void> Function()? beforePublish,
    void Function(FileStamp?)? onPublishStamp,
    String? at,
    bool Function()? stillAllowed,
    CoordinationCheck? expect,
  }) async {
    if (failNew) throw const FileSystemException('injected');
    return super.saveNew(page, beforePublish: beforePublish, onPublishStamp: onPublishStamp, at: at, stillAllowed: stillAllowed, expect: expect);
  }
}

void main() {
  late Directory root;
  late Directory pages;
  late Directory extra;
  late Directory app;
  late List<Notebook> opened;
  late List<String> notices;
  late _Store store;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_put_back_owed');
    pages = await Directory('${root.path}/pages').create();
    extra = await Directory('${root.path}/Elsewhere').create();
    app = await Directory('${root.path}/app').create();
    opened = [];
    notices = [];
    store = _Store(pages);
    Notebook.pairLockLimit = const Duration(milliseconds: 150);
    Notebook.pairRetryDelay = const Duration(milliseconds: 10);
  });
  tearDown(() async {
    Notebook.pairLockLimit = const Duration(seconds: 5);
    Notebook.pairRetryDelay = const Duration(milliseconds: 500);
    Notebook.forceCopyMoveForTest = false;
    Notebook.forcePutBackCannotRenameForTest = false;
    Notebook.placeholderMarksForTest = {};
    Notebook.scanSlowForTest = const Duration(milliseconds: 30);
    Notebook.unhydratableForTest = {};
    attachmentBeforePublishHook = null;
    unregisterCoordinator(root.path);
    for (final nb in opened) {
      await nb.flush();
      nb.dispose();
    }
    await deleteTestFolder(root);
  });

  Notebook make({PageStore? at, bool recovery = false}) {
    final nb = Notebook(
      at ?? store,
      buildModules(),
      saveDelay: Duration.zero,
      bindersFile: File('${app.path}/binders.json'),
      recoveryDirectory: recovery ? Directory('${root.path}/rec') : null,
      folderCheckInterval: Duration.zero,
    );
    nb.attachmentNotices.listen(notices.add);
    opened.add(nb);
    return nb;
  }

  Uint8List bytesOf(int n) => Uint8List.fromList(List.generate(30, (i) => n * 7 + i));
  String hashName(int n) => attachmentFileName(contentHash(bytesOf(n)), 'bin');

  void giveAssets(String id, int files, {Directory? dir}) {
    final d = Directory('${(dir ?? pages).path}/${assetsFolderName(id)}')..createSync(recursive: true);
    for (var i = 1; i <= files; i++) {
      File('${d.path}/${hashName(i)}').writeAsBytesSync(bytesOf(i));
    }
  }

  Future<(Notebook, String, String)> world({int files = 1}) async {
    final nb = make();
    await nb.load();
    final keep = nb.currentId!;
    final a = await nb.createPage();
    await nb.open(a);
    await nb.flush();
    giveAssets(a, files);
    return (nb, a, keep);
  }

  Directory trashDir() => Directory('${app.path}/deleted-attachments');
  List<File> trashFiles() => trashDir().existsSync() ? trashDir().listSync(recursive: true).whereType<File>().toList() : [];
  File live(String id, int n, [Directory? dir]) => File('${(dir ?? pages).path}/${assetsFolderName(id)}/${hashName(n)}');
  List<Directory> inPlace(String id, [Directory? dir]) => [
    for (final e in (dir ?? pages).listSync())
      if (e is Directory && RegExp('^${RegExp.escape(id)}\\.deleted-[0-9a-f]{12}\\.assets\$').hasMatch(e.path.split(RegExp(r'[\\/]')).last)) e,
  ];

  Future<void> until(bool Function() ok, {int ms = 5000, String what = 'the condition'}) async {
    final end = DateTime.now().add(Duration(milliseconds: ms) * realIoScale);
    final asked = Polled(ok);
    while (!asked.holds()) {
      if (DateTime.now().isAfter(end)) fail('timed out waiting for $what${asked.lastError}');
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  // Waits for the put-back of page [id] to end: a file is [there] before the
  // rest have moved, and the page is busy until the last one has.
  Future<void> putBack(Notebook nb, String id, bool Function() there, {String what = 'the put-back'}) =>
      until(() => there() && !nb.isBusy(id), what: what);

  Future<void> quiet() => Future<void>.delayed(const Duration(milliseconds: 250));

  // Every move of a set-aside folder or its files is refused (busy) until
  // [clear]: nothing is moved, nothing is lost.
  void refuseMoves() {
    registerCoordinator(
      root.path,
      _Refuser((w) => w.intents.any((i) => i.kind == CoordinationKind.move && (i.path.contains('deleted-attachments') || i.path.contains('.deleted-')))),
    );
  }

  void clear() => unregisterCoordinator(root.path);

  Future<void> undoFails(Notebook nb, DeletedPages deleted) =>
      expectLater(nb.undoDelete(deleted), throwsA(isA<NotebookException>()));

  Set<String> idsOf(Notebook nb) {
    final out = <String>{};
    void walk(List<PageMeta> l) {
      for (final p in l) {
        out.add(p.id);
        walk(nb.tree.childrenOf(p.id));
      }
    }

    walk(nb.tree.roots);
    return out;
  }

  String pageText(String id) => File('${pages.path}/$id.canvas').readAsStringSync();

  group('1. owed (R-2)', () {
    for (final inPlaceSet in [false, true]) {
      final kind = inPlaceSet ? 'in place' : 'deleted-attachments';
      test('an attachment put-back that fails after the page is back stays owed; a folder check puts it back ($kind)', () async {
        final (nb, a, _) = await world();
        Notebook.forceCopyMoveForTest = inPlaceSet;
        final deleted = await nb.delete(a);
        Notebook.forceCopyMoveForTest = false;
        refuseMoves();
        await undoFails(nb, deleted);
        expect(idsOf(nb), contains(a), reason: 'the page is back');
        expect(live(a, 1).existsSync(), isFalse);
        expect(nb.assetsOwedAtExit, hasLength(1), reason: 'the folder is still tied to its page');
        expect(nb.assetsOwedAtExit.single.inPlace, inPlaceSet);
        // Letting the delete go doesn't expire what is owed.
        nb.discardDeleted(deleted);
        await quiet();
        expect(nb.assetsOwedAtExit, hasLength(1));
        clear();
        await nb.checkFolders();
        await putBack(nb, a, () => live(a, 1).existsSync());
        expect(live(a, 1).readAsBytesSync(), bytesOf(1));
        expect(trashFiles(), isEmpty);
        expect(inPlace(a), isEmpty);
        expect(nb.assetsOwedAtExit, isEmpty);
      });

      test('a check of the page file puts it back ($kind)', () async {
        final (nb, a, _) = await world();
        Notebook.forceCopyMoveForTest = inPlaceSet;
        final deleted = await nb.delete(a);
        Notebook.forceCopyMoveForTest = false;
        refuseMoves();
        await undoFails(nb, deleted);
        clear();
        await nb.checkFile('${pages.path}/$a.canvas');
        await putBack(nb, a, () => live(a, 1).existsSync());
        expect(trashFiles(), isEmpty);
        expect(inPlace(a), isEmpty);
        expect(nb.assetsOwedAtExit, isEmpty);
      });
    }
  });

  group('2. held (R-3)', () {
    test('an attachment put-back and the page write both fail: held; an Undo retry puts both back', () async {
      final (nb, a, _) = await world();
      final deleted = await nb.delete(a);
      refuseMoves();
      store.failNew = true;
      await expectLater(nb.undoDelete(deleted), throwsA(isA<PagesNotRestoredException>()));
      expect(nb.isHeldDelete(deleted), isTrue);
      clear();
      store.failNew = false;
      await nb.undoDelete(deleted);
      expect(nb.isPendingDelete(deleted), isFalse);
      expect(idsOf(nb), contains(a));
      expect(live(a, 1).readAsBytesSync(), bytesOf(1));
      expect(trashFiles(), isEmpty);
    });

    test('guard: copy-and-keep, then the page write fails; a second Undo writes the page and says nothing about attachments', () async {
      final (nb, a, _) = await world(files: 2);
      final deleted = await nb.delete(a);
      Notebook.forcePutBackCannotRenameForTest = true;
      store.failNew = true;
      await expectLater(nb.undoDelete(deleted), throwsA(isA<PagesNotRestoredException>()));
      expect(live(a, 1).readAsBytesSync(), bytesOf(1), reason: 'copied');
      expect(trashFiles(), hasLength(2), reason: 'the originals are kept');
      store.failNew = false;
      final before = notices.length;
      await nb.undoDelete(deleted); // the end state: nothing more to do, nothing thrown
      expect(nb.isPendingDelete(deleted), isFalse);
      expect(idsOf(nb), contains(a));
      expect(notices.skip(before), isEmpty, reason: 'no attachment notice');
      expect(trashFiles(), hasLength(2), reason: 'the duplicates stay');
      expect(trashFiles().map((f) => f.readAsBytesSync()), unorderedEquals([bytesOf(1), bytesOf(2)]));
    });
  });

  group('3. quit', () {
    test('the exit list names a deleted-attachments folder, an in-place one and a held entry\'s; a fresh start puts back the first', () async {
      final (nb, a, _) = await world();
      final b = await nb.createPage();
      final c = await nb.createPage();
      await nb.flush();
      giveAssets(b, 1);
      giveAssets(c, 1);
      // a: deleted-attachments, page back, attachments owed.
      final da = await nb.delete(a);
      refuseMoves();
      await undoFails(nb, da);
      // b: in place, page back, attachments owed.
      clear();
      Notebook.forceCopyMoveForTest = true;
      final db = await nb.delete(b);
      Notebook.forceCopyMoveForTest = false;
      refuseMoves();
      await undoFails(nb, db);
      // c: held (its page write fails too).
      clear();
      final dc = await nb.delete(c);
      refuseMoves();
      store.failNew = true;
      await expectLater(nb.undoDelete(dc), throwsA(isA<PagesNotRestoredException>()));
      clear();
      store.failNew = false;
      final asideB = inPlace(b).single.path;
      expect(await nb.prepareToExit(), isTrue);
      final owed = {for (final o in nb.assetsOwedAtExit) o.path: o.inPlace};
      expect(owed, hasLength(3));
      expect(owed.entries.where((e) => e.value).map((e) => e.key), [asideB], reason: 'only b\'s is in place');
      expect(owed.keys.where((p) => p.contains('deleted-attachments')), hasLength(2), reason: 'a, and the held c');
      expect(File('$asideB/${hashName(1)}').readAsBytesSync(), bytesOf(1));
      // A fresh notebook, the cause cleared: the deleted-attachments folders go back, the in-place one stays.
      nb.dispose();
      opened.remove(nb);
      final again = make();
      await again.load();
      await until(() => live(a, 1).existsSync() && live(c, 1).existsSync() && !again.isBusy(a) && !again.isBusy(c), what: 'the scan');
      expect(live(a, 1).readAsBytesSync(), bytesOf(1));
      expect(live(c, 1).readAsBytesSync(), bytesOf(1));
      expect(trashFiles(), isEmpty);
      expect(File('$asideB/${hashName(1)}').readAsBytesSync(), bytesOf(1), reason: 'an in-place folder is never touched');
      expect(live(b, 1).existsSync(), isFalse);
      expect(notices.where((n) => n.contains('were put back')), hasLength(1));
    });
  });

  group('4. kill at each step (a fresh notebook, no quit)', () {
    test('the set-aside and the page file: the scan puts it back', () async {
      final (nb, a, _) = await world(files: 2);
      final text = pageText(a);
      await nb.delete(a);
      File('${pages.path}/$a.canvas').writeAsStringSync(text); // the page was written, then the app was killed
      nb.dispose();
      opened.remove(nb);
      final again = make();
      await again.load();
      await putBack(again, a, () => live(a, 1).existsSync() && live(a, 2).existsSync(), what: 'the scan');
      expect(trashFiles(), isEmpty);
    });

    test('a half-moved folder: the scan finishes it', () async {
      final (nb, a, _) = await world(files: 2);
      final text = pageText(a);
      await nb.delete(a);
      File('${pages.path}/$a.canvas').writeAsStringSync(text);
      final first = trashFiles().singleWhere((f) => f.path.endsWith(hashName(1)));
      Directory('${pages.path}/${assetsFolderName(a)}').createSync();
      await userMove(first, live(a, 1).path);
      nb.dispose();
      opened.remove(nb);
      final again = make();
      await again.load();
      await putBack(again, a, () => live(a, 2).existsSync(), what: 'the scan');
      expect(live(a, 1).readAsBytesSync(), bytesOf(1));
      expect(trashFiles(), isEmpty);
    });

    test('only an -undo- copy of the page: a fresh notebook lists it and the scan puts the folder back', () async {
      final (nb, a, _) = await world();
      final text = pageText(a);
      await nb.delete(a);
      File('${pages.path}/${conflictCopyName('$a.canvas', label: 'undo')}').writeAsStringSync(text);
      nb.dispose();
      opened.remove(nb);
      final again = make();
      await again.load();
      await putBack(again, a, () => live(a, 1).existsSync(), what: 'the scan');
      expect(trashFiles(), isEmpty);
    });

    test('guard: a page that is not listed leaves the folder byte-identical and untouched', () async {
      final (nb, a, _) = await world();
      await nb.delete(a);
      final before = {for (final f in trashFiles()) f.path: f.readAsBytesSync()};
      nb.dispose();
      opened.remove(nb);
      final again = make();
      await again.load();
      await again.checkFolders();
      await quiet();
      expect({for (final f in trashFiles()) f.path: f.readAsBytesSync()}, before);
      expect(Directory('${pages.path}/${assetsFolderName(a)}').existsSync(), isFalse, reason: 'no orphan folder');
    });

    test('an empty set-aside is not "done": it is pruned, never put back as an empty folder', () async {
      final (nb, a, _) = await world();
      final text = pageText(a);
      await nb.delete(a);
      for (final f in trashFiles()) {
        f.deleteSync(); // nothing is left in the set-aside
      }
      File('${pages.path}/$a.canvas').writeAsStringSync(text);
      nb.dispose();
      opened.remove(nb);
      final again = make();
      await again.load();
      await again.checkFolders();
      await quiet();
      expect(trashFiles(), isEmpty);
      expect(trashDir().listSync(recursive: true), isEmpty, reason: 'the empty folders went');
      expect(Directory('${pages.path}/${assetsFolderName(a)}').existsSync(), isFalse, reason: 'no empty <id>.assets');
      expect(again.assetsSeenForTest, isEmpty);
    });
  });

  group('5. an unavailable drive', () {
    test('a deleted-attachments folder whose location is away at launch is put back at the next folder check', () async {
      final nb = make();
      await nb.load();
      final x = await nb.createPage(folderPath: extra.path);
      await nb.flush();
      giveAssets(x, 1, dir: extra);
      final text = File('${extra.path}/$x.canvas').readAsStringSync();
      await nb.delete(x);
      File('${extra.path}/$x.canvas').writeAsStringSync(text);
      nb.dispose();
      opened.remove(nb);
      await userMove(extra, '${root.path}/Elsewhere-away');
      final again = make();
      await again.load();
      await again.checkFolders();
      expect(trashFiles(), hasLength(1), reason: 'the location is away: untouched');
      await userMove(Directory('${root.path}/Elsewhere-away'), extra.path);
      await again.checkFolders();
      await putBack(again, x, () => live(x, 1, extra).existsSync());
      expect(trashFiles(), isEmpty);
    });

    test('an owed in-place folder whose location goes away and comes back is retried and put back', () async {
      final nb = make();
      await nb.load();
      final x = await nb.createPage(folderPath: extra.path);
      await nb.flush();
      giveAssets(x, 1, dir: extra);
      Notebook.forceCopyMoveForTest = true;
      final deleted = await nb.delete(x);
      Notebook.forceCopyMoveForTest = false;
      expect(inPlace(x, extra), hasLength(1));
      refuseMoves();
      await undoFails(nb, deleted);
      clear();
      await userMove(extra, '${root.path}/Elsewhere-away');
      await nb.checkFolders();
      await userMove(Directory('${root.path}/Elsewhere-away'), extra.path);
      await nb.checkFolders();
      await putBack(nb, x, () => live(x, 1, extra).existsSync(), what: 'the retry');
      expect(inPlace(x, extra), isEmpty);
      expect(nb.assetsOwedAtExit, isEmpty);
    });
  });

  group('6. copy-and-keep', () {
    test('the first put-back copies and keeps; the entry is not owed; a second launch says nothing and changes nothing', () async {
      final (nb, a, _) = await world(files: 2);
      final deleted = await nb.delete(a);
      Notebook.forcePutBackCannotRenameForTest = true;
      await undoFails(nb, deleted);
      Notebook.forcePutBackCannotRenameForTest = false;
      expect(live(a, 1).readAsBytesSync(), bytesOf(1));
      expect(live(a, 2).readAsBytesSync(), bytesOf(2));
      expect(trashFiles(), hasLength(2), reason: 'the duplicates stay');
      expect(nb.assetsOwedAtExit, isEmpty, reason: 'nothing is owed');
      await nb.checkFolders();
      await quiet();
      expect(trashFiles(), hasLength(2));
      nb.dispose();
      opened.remove(nb);
      notices.clear();
      var moves = 0; // the end state is found before any move is tried
      registerCoordinator(root.path, _Refuser((w) {
        if (w.intents.any((i) => i.kind == CoordinationKind.move && i.path.contains('deleted-attachments'))) moves++;
        return false;
      }));
      final again = make();
      await again.load();
      await again.checkFolders();
      await quiet();
      expect(notices, isEmpty, reason: 'guard: nothing is said at the second launch');
      expect(trashFiles(), hasLength(2));
      expect(live(a, 1).readAsBytesSync(), bytesOf(1));
      expect(again.assetsSeenForTest.values, [PutBackEnd.done]);
      expect(moves, 0, reason: 'a folder at its end state is not moved');
    });
  });

  group('7. a file that differs from its target', () {
    test('stays owed and byte-identical; named once; an unchanged folder is not compared again', () async {
      final (nb, a, _) = await world(files: 0);
      File('${pages.path}/${assetsFolderName(a)}/notes.txt')
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('mine');
      final text = pageText(a);
      await nb.delete(a);
      File('${pages.path}/$a.canvas').writeAsStringSync(text);
      Directory('${pages.path}/${assetsFolderName(a)}').createSync();
      File('${pages.path}/${assetsFolderName(a)}/notes.txt').writeAsStringSync('theirs');
      nb.dispose();
      opened.remove(nb);
      final again = make();
      await again.load();
      await quiet();
      final kept = trashFiles().single;
      expect(kept.readAsStringSync(), 'mine');
      expect(File('${pages.path}/${assetsFolderName(a)}/notes.txt').readAsStringSync(), 'theirs');
      expect(notices.where((n) => n.contains('could not be put back')), hasLength(1));
      expect(again.assetsSeenForTest.values, [PutBackEnd.differing]);
      final checks = putBackEndChecks;
      await again.checkFolders();
      await again.checkFolders();
      expect(putBackEndChecks, checks, reason: 'nothing changed: not compared again');
      expect(notices.where((n) => n.contains('could not be put back')), hasLength(1), reason: 'said once per session');
      expect(kept.readAsStringSync(), 'mine');
      // A change of the target is looked at again.
      File('${pages.path}/${assetsFolderName(a)}/notes.txt').writeAsStringSync('mine');
      await again.checkFolders();
      expect(putBackEndChecks, greaterThan(checks));
      expect(again.assetsSeenForTest.values, [PutBackEnd.done]);
    });
  });

  group('R-3 (design review 4): an obstruction that clears with no file change is retried', () {
    // The page `a` is listed and its attachments are in the trash; [mark] makes
    // a read fail without changing any file, and [clearMarks] ends it.
    Future<(Notebook, String)> setUpAside({required bool targetAlso}) async {
      final (nb, a, _) = await world();
      final text = pageText(a);
      await nb.delete(a);
      File('${pages.path}/$a.canvas').writeAsStringSync(text);
      if (targetAlso) {
        giveAssets(a, 1); // the same file is already in place
      }
      nb.dispose();
      opened.remove(nb);
      return (make(), a);
    }

    test('a refused read of the target (not downloaded) clears: the next folder check finds the end state', () async {
      final (again, a) = await setUpAside(targetAlso: true);
      Notebook.placeholderMarksForTest = {fileStamp(live(a, 1).path)!};
      await again.load();
      expect(again.assetsSeenForTest, isEmpty, reason: 'a failed read is not a verdict');
      expect(trashFiles(), hasLength(1));
      Notebook.placeholderMarksForTest = {}; // no file changed
      await again.checkFolders();
      expect(again.assetsSeenForTest.values, [PutBackEnd.done]);
      expect(trashFiles(), hasLength(1), reason: 'the duplicate stays');
      expect(live(a, 1).readAsBytesSync(), bytesOf(1));
    });

    test('a source that can not be read now unlocks: the next folder check puts it back', () async {
      final (again, a) = await setUpAside(targetAlso: false);
      final source = trashFiles().single;
      Notebook.placeholderMarksForTest = {fileStamp(source.path)!};
      Notebook.unhydratableForTest = {fileStamp(source.path)!};
      await again.load();
      expect(live(a, 1).existsSync(), isFalse);
      expect(source.existsSync(), isTrue);
      Notebook.placeholderMarksForTest = {}; // unlocked; no file changed
      Notebook.unhydratableForTest = {};
      await again.checkFolders();
      await putBack(again, a, () => live(a, 1).existsSync());
      expect(live(a, 1).readAsBytesSync(), bytesOf(1));
      expect(trashFiles(), isEmpty);
    });

    // A damaged hash-named target is repaired by a put-back when the source reads ok, so a
    // source that can't be read now, or a refused move aside, is no verdict.
    void damageTarget(String a) {
      Directory('${pages.path}/${assetsFolderName(a)}').createSync(recursive: true);
      live(a, 1).writeAsBytesSync(bytesOf(2)); // not the bytes its name says
    }

    List<File> damagedKeptFiles(String a) => [
      for (final e in Directory('${pages.path}/${assetsFolderName(a)}').listSync().whereType<File>())
        if (e.path.contains(damagedMarker)) e,
    ];

    test('a damaged target and a source whose read fails now (any platform): the next folder check repairs it', () async {
      final (again, a) = await setUpAside(targetAlso: false);
      damageTarget(a);
      storedReadObserver = (path) {
        if (path.contains('deleted-attachments')) throw FileSystemException('locked', path);
      };
      addTearDown(() => storedReadObserver = null);
      await again.load();
      expect(live(a, 1).readAsBytesSync(), bytesOf(2), reason: 'nothing could be put back');
      expect(again.assetsSeenForTest, isEmpty, reason: 'a source that can not be read is no verdict');
      storedReadObserver = null; // no file changed
      await again.checkFolders();
      await until(() => readNow(live(a, 1).readAsBytesSync)?.length == 30 && damagedKeptFiles(a).isNotEmpty && !again.isBusy(a), what: 'the repair');
      expect(live(a, 1).readAsBytesSync(), bytesOf(1));
      expect(damagedKeptFiles(a).single.readAsBytesSync(), bytesOf(2), reason: 'the damaged bytes are kept');
    });

    test('a damaged target and a source that is locked (really) now: the next folder check repairs it', () async {
      final (again, a) = await setUpAside(targetAlso: false);
      damageTarget(a);
      final source = trashFiles().single;
      final lock = source.openSync()..lockSync(FileLock.exclusive);
      try {
        try {
          source.readAsBytesSync();
        } on FileSystemException {
          // locked for reading, as on Windows
        }
        await again.load();
        expect(live(a, 1).readAsBytesSync(), bytesOf(2), reason: 'nothing could be put back');
        expect(again.assetsSeenForTest, isEmpty, reason: 'a source that can not be read is no verdict');
      } finally {
        lock.unlockSync();
        lock.closeSync();
      }
      await again.checkFolders(); // unlocked; no file changed
      await until(() => readNow(live(a, 1).readAsBytesSync)?.length == 30 && damagedKeptFiles(a).isNotEmpty && !again.isBusy(a), what: 'the repair');
      expect(live(a, 1).readAsBytesSync(), bytesOf(1));
      expect(damagedKeptFiles(a).single.readAsBytesSync(), bytesOf(2), reason: 'the damaged bytes are kept');
    }, skip: Platform.isWindows ? false : 'a file lock blocks other reads on Windows only');

    test('a damaged target whose move aside is refused for now: the next folder check repairs it', () async {
      final (again, a) = await setUpAside(targetAlso: false);
      damageTarget(a);
      registerCoordinator(root.path, _Refuser((w) => w.intents.any((i) => i.kind == CoordinationKind.move && i.path.startsWith(pages.path))));
      await again.load();
      expect(live(a, 1).readAsBytesSync(), bytesOf(2), reason: 'the damaged file stays while the move is refused');
      expect(again.assetsSeenForTest, isEmpty, reason: 'a refused move aside is no verdict');
      clear(); // no file changed
      await again.checkFolders();
      await until(() => readNow(live(a, 1).readAsBytesSync)?.length == 30 && damagedKeptFiles(a).isNotEmpty && !again.isBusy(a), what: 'the repair');
      expect(live(a, 1).readAsBytesSync(), bytesOf(1));
    });

    test('a verdict is kept only if the folder is as it was when its end state was read', () async {
      final (again, a) = await setUpAside(targetAlso: true);
      final source = trashFiles().single;
      var fired = false;
      storedReadObserver = (path) {
        // Another file arrives in the set-aside while the target is being read for the comparison.
        if (fired || !path.contains(assetsFolderName(a)) || path.contains('deleted-attachments')) return;
        fired = true;
        File('${source.parent.path}/${hashName(4)}').writeAsBytesSync(bytesOf(4));
      };
      addTearDown(() => storedReadObserver = null);
      await again.load();
      storedReadObserver = null;
      expect(fired, isTrue);
      expect(again.assetsSeenForTest, isEmpty, reason: 'the folder changed while it was compared: not a verdict');
    });

    test('a damaged target and a damaged source is a verified difference: cached, not retried', () async {
      final (again, a) = await setUpAside(targetAlso: false);
      damageTarget(a);
      trashFiles().single.writeAsBytesSync(bytesOf(3)); // the source is damaged too
      await again.load();
      expect(again.assetsSeenForTest.values, [PutBackEnd.differing]);
      final before = putBackEndChecks;
      await again.checkFolders();
      expect(putBackEndChecks, before, reason: 'nothing changed: not compared again');
    });
  });

    test('an owed retry that keeps a damaged target through copy-and-keep names it (0139)', () async {
      final (nb, a, _) = await world();
      final deleted = await nb.delete(a);
      refuseMoves();
      await undoFails(nb, deleted);
      Directory('${pages.path}/${assetsFolderName(a)}').createSync(recursive: true);
      live(a, 1).writeAsBytesSync(bytesOf(2)); // damaged: not the bytes its name says
      clear();
      Notebook.forcePutBackCannotRenameForTest = true;
      await nb.checkFolders();
      await until(() => nb.assetsOwedAtExit.isEmpty, what: 'the retry');
      await quiet();
      Notebook.forcePutBackCannotRenameForTest = false;
      expect(live(a, 1).readAsBytesSync(), bytesOf(1), reason: 'repaired');
      expect(notices.where((n) => n.contains('damaged copy')), isNotEmpty, reason: 'the kept damaged copy is named: $notices');
    });

  group('8. busy (B2, B1)', () {
    test('guard: a scan or retry while the page is busy touches nothing and leaves no orphan; it is put back afterwards', () async {
      final (nb, a, _) = await world();
      final deleted = await nb.delete(a);
      refuseMoves();
      await undoFails(nb, deleted);
      clear();
      nb.setBusyForTest(a, true); // a delete or a move of the page is under way
      await nb.checkFolders();
      await nb.checkFile('${pages.path}/$a.canvas');
      await quiet();
      expect(trashFiles(), hasLength(1));
      expect(live(a, 1).existsSync(), isFalse);
      expect(nb.assetsOwedAtExit, hasLength(1));
      nb.setBusyForTest(a, false);
      await nb.checkFolders();
      await putBack(nb, a, () => live(a, 1).existsSync(), what: 'the put-back after the busy ends');
      expect(trashFiles(), isEmpty);
    });

    test('a copy put-back held between files refuses a delete, even after a detached save came and went; the delete follows', () async {
      final (nb, a, _) = await world(files: 2);
      final deleted = await nb.delete(a);
      refuseMoves();
      await undoFails(nb, deleted);
      clear();
      Notebook.forcePutBackCannotRenameForTest = true;
      final reached = Completer<void>();
      final gate = Completer<void>();
      addTearDown(() {
        if (!gate.isCompleted) gate.complete();
      });
      var n = 0;
      attachmentBeforePublishHook = (target) async {
        if (++n == 2) {
          reached.complete();
          await gate.future;
        }
      };
      await nb.checkFile('${pages.path}/$a.canvas'); // starts the retry as a job of its own
      await reached.future.timeout(const Duration(seconds: 10));
      expect(nb.isBusy(a), isTrue);
      await expectLater(
        nb.delete(a),
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains('being put back'))),
      );
      // A detached save of the page starts and ends meanwhile: the hold stays.
      nb.setBusyForTest(a, true);
      nb.setBusyForTest(a, false);
      expect(nb.isBusy(a), isTrue, reason: 'the put-back still holds the page');
      await expectLater(nb.delete(a), throwsA(isA<NotebookException>()));
      // A second attempt at the same folder is refused while the first runs.
      await nb.checkFile('${pages.path}/$a.canvas');
      gate.complete();
      await until(() => !nb.isBusy(a), what: 'the put-back to end');
      attachmentBeforePublishHook = null;
      Notebook.forcePutBackCannotRenameForTest = false;
      expect(nb.isBusy(a), isFalse);
      expect(live(a, 1).readAsBytesSync(), bytesOf(1));
      expect(live(a, 2).readAsBytesSync(), bytesOf(2));
      final again = await nb.delete(a);
      expect(idsOf(nb), isNot(contains(a)), reason: 'the delete went through once the put-back ended');
      await nb.undoDelete(again);
      expect(live(a, 1).readAsBytesSync(), bytesOf(1));
    });

    // A copy put-back of page [a]'s two files, held between them (the second publish waits on
    // the returned gate). The retry is started as a job of its own through [nb]'s page check.
    Future<(Completer<void>, List<String>)> holdPutBack(Notebook nb, String a, {bool wait = true}) async {
      Notebook.forcePutBackCannotRenameForTest = true;
      final reached = Completer<void>();
      final gate = Completer<void>();
      final calls = <String>[];
      addTearDown(() {
        if (!gate.isCompleted) gate.complete();
      });
      attachmentBeforePublishHook = (target) async {
        calls.add(target);
        if (calls.length == 2) {
          reached.complete();
          await gate.future;
        }
      };
      unawaited(nb.checkFile('${pages.path}/$a.canvas'));
      if (wait) await reached.future.timeout(const Duration(seconds: 10));
      return (gate, calls);
    }

    Future<(Notebook, String)> owedWorld({bool recovery = false}) async {
      final nb = make(recovery: recovery);
      await nb.load();
      final a = await nb.createPage();
      await nb.open(a);
      await nb.flush();
      giveAssets(a, 2);
      final deleted = await nb.delete(a);
      refuseMoves();
      await undoFails(nb, deleted);
      clear();
      return (nb, a);
    }

    test('a move of the page is refused while its attachments are being put back', () async {
      final (nb, a) = await owedWorld();
      final binder = await nb.addBinder(extra.path);
      final (gate, _) = await holdPutBack(nb, a);
      await expectLater(
        nb.moveToLocation(a, binderPath: binder.path),
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains('being put back'))),
      );
      expect(nb.isBusy(a), isTrue);
      gate.complete();
      await until(() => !nb.isBusy(a), what: 'the put-back to end');
      Notebook.forcePutBackCannotRenameForTest = false;
      attachmentBeforePublishHook = null;
      expect(File('${pages.path}/$a.canvas').existsSync(), isTrue, reason: 'the page did not move');
      expect(live(a, 2).readAsBytesSync(), bytesOf(2));
    });

    test('a second put-back of the same folder, while the first runs, is transient and touches nothing', () async {
      final (nb, a) = await owedWorld();
      final (gate, calls) = await holdPutBack(nb, a);
      expect(calls, hasLength(2));
      final seen = nb.assetsSeenForTest.length;
      await nb.checkFile('${pages.path}/$a.canvas'); // the second attempt
      await nb.checkFolders();
      expect(calls, hasLength(2), reason: 'it published nothing');
      expect(live(a, 1).existsSync() && live(a, 2).existsSync(), isFalse, reason: 'one file is still waiting');
      expect(nb.assetsSeenForTest.length, seen, reason: 'no verdict was recorded by the second attempt');
      expect(nb.assetsOwedAtExit, isNotEmpty, reason: 'the folder is still owed');
      gate.complete();
      await until(() => !nb.isBusy(a), what: 'the put-back to end');
      Notebook.forcePutBackCannotRenameForTest = false;
      attachmentBeforePublishHook = null;
      expect(calls, hasLength(2));
      expect(live(a, 1).readAsBytesSync(), bytesOf(1));
      expect(live(a, 2).readAsBytesSync(), bytesOf(2));
    });

    test('a delete and a move tried at the sync point of a put-back are refused; the put-back goes on', () async {
      final (nb, a) = await owedWorld();
      final binder = await nb.addBinder(extra.path);
      final errors = <Object>[];
      nb.syncHook = (point, path) async {
        if (point != 'move-dir-before-lock' || !path.contains('deleted-attachments')) return;
        nb.syncHook = null;
        try {
          await nb.delete(a);
        } on Object catch (e) {
          errors.add(e);
        }
        try {
          await nb.moveToLocation(a, binderPath: binder.path);
        } on Object catch (e) {
          errors.add(e);
        }
      };
      addTearDown(() => nb.syncHook = null);
      await nb.checkFile('${pages.path}/$a.canvas');
      await putBack(nb, a, () => live(a, 1).existsSync() && live(a, 2).existsSync());
      expect(errors, hasLength(2));
      for (final e in errors) {
        expect(e, isA<NotebookException>().having((e) => e.message, 'message', contains('being put back')));
      }
      expect(File('${pages.path}/$a.canvas').existsSync(), isTrue);
      expect(live(a, 1).readAsBytesSync(), bytesOf(1));
      expect(trashFiles(), isEmpty);
    });

    test('a put-back that starts while the kept-changes question is open refuses the delete after it', () async {
      final (nb, a) = await owedWorld(recovery: true);
      final text = pageText(a);
      final codec = buildModules().codecs.codecFor('noted.note')!;
      final y = commitBox(
        createBox(codec, const Bounds(10, 10, 200, 40)),
        codec,
        codec.decode({
          'document': {
            'type': 'page',
            'children': [
              {
                'type': 'paragraph',
                'data': {
                  'delta': [
                    {'insert': 'kept'},
                  ],
                },
              },
            ],
          },
        }, 1),
      );
      await RecoveryStore(Directory('${root.path}/rec')).write(folder: pages.path, page: readPage(text).insertNode(y), baseText: text, time: DateTime.now());
      await nb.refreshRecoveryIndexForTest();
      Completer<void>? gate;
      List<String>? calls;
      final asked = <UserQuestion>[];
      nb.questioner = (q, t) async {
        asked.add(q);
        final held = await holdPutBack(nb, a); // the put-back starts and holds while the question is open
        gate = held.$1;
        calls = held.$2;
        return true; // the user says delete
      };
      addTearDown(() => nb.questioner = null);
      await expectLater(
        nb.delete(a),
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains('being put back'))),
      );
      expect(asked, [UserQuestion.deleteKept]);
      expect(File('${pages.path}/$a.canvas').existsSync(), isTrue, reason: 'the page was not deleted');
      gate!.complete();
      await until(() => !nb.isBusy(a), what: 'the put-back to end');
      Notebook.forcePutBackCannotRenameForTest = false;
      attachmentBeforePublishHook = null;
      expect(calls, hasLength(2));
      expect(live(a, 1).readAsBytesSync(), bytesOf(1));
      expect(live(a, 2).readAsBytesSync(), bytesOf(2));
      expect(idsOf(nb), contains(a));
    });
  });

  group('owed retry does not schedule itself', () {
    String chosenPath() => '${pages.path}/chosen.canvas';
    // Page `a` lives in a chosen file (`<id>-DESKTOP-9.canvas`: a copy another machine made,
    // the original name gone) and is closed. Every move of its set-aside is refused for good.
    Future<(Notebook, String, int Function())> chosenWorld() async {
      final nb = make();
      await nb.load();
      final a = nb.currentId!;
      await nb.flush();
      final canonical = '${pages.path}/$a.canvas';
      await userMove(File(canonical), chosenPath());
      await nb.checkFile(canonical);
      await nb.checkFile(chosenPath());
      await nb.adoptUnlistedPageFile(chosenPath(), a);
      await nb.createPage(); // another page is open: a is closed
      await nb.flush();
      expect(nb.chosenFileForTest(a).path, isNotNull, reason: 'a file is chosen for the page');
      giveAssets(a, 1);
      var refused = 0;
      registerCoordinator(
        root.path,
        _Refuser((w) {
          final r = w.intents.any((i) => i.kind == CoordinationKind.move && (i.path.contains('deleted-attachments') || i.path.contains('.deleted-')));
          if (r) refused++;
          return r;
        }),
      );
      final deleted = await nb.delete(a);
      await undoFails(nb, deleted);
      return (nb, a, () => refused);
    }

    test('attempts stop between outside events; clearing the refusal and one check puts it back', () async {
      final (nb, a, attempts) = await chosenWorld();
      expect(nb.assetsOwedAtExit, hasLength(1), reason: 'owed');
      await nb.checkFile(chosenPath()); // an outside event
      await Future<void>.delayed(const Duration(milliseconds: 700)); // whatever one event sets going ends
      final first = attempts();
      await Future<void>.delayed(const Duration(milliseconds: 800));
      final second = attempts();
      expect(second, first, reason: 'no attempts without an outside event');
      // Outside events keep trying only while something changes, then back off (folder checks still try).
      for (var i = 0; i < 6; i++) {
        await nb.checkFile(chosenPath());
        await quiet();
      }
      final afterMany = attempts();
      await nb.checkFile(chosenPath());
      await quiet();
      expect(attempts(), afterMany, reason: 'backed off: an unchanged folder is not tried at every page check');
      final beforeFolder = attempts();
      await nb.checkFolders();
      await quiet();
      expect(attempts(), greaterThan(beforeFolder), reason: 'a folder check always tries');
      clear();
      await nb.checkFolders();
      await putBack(nb, a, () => live(a, 1).existsSync());
      expect(nb.assetsOwedAtExit, isEmpty);
    });
  });

  group('scan throttle', () {
    // Every scan counts as a slow listing here.
    setUp(() => Notebook.scanSlowForTest = Duration.zero);

    test('a slow listing that left nothing to retry makes the next scan wait', () async {
      final (nb, a, keep) = await world();
      final text = pageText(a);
      await nb.delete(a);
      File('${pages.path}/$a.canvas').writeAsStringSync(text);
      giveAssets(a, 1); // the same file is in place: done, nothing to retry
      nb.dispose();
      opened.remove(nb);
      final again = make();
      await again.load(); // a slow scan that settles
      expect(again.assetsSeenForTest.values, [PutBackEnd.done]);
      // Another set-aside appears for a listed page.
      final batch = Directory('${trashDir().path}/other')..createSync(recursive: true);
      final folder = Directory('${batch.path}/${assetsFolderName(keep)}')..createSync();
      File('${folder.path}/${hashName(5)}').writeAsBytesSync(bytesOf(5));
      await again.checkFolders(); // the scan waits
      await quiet();
      expect(live(keep, 5).existsSync(), isFalse, reason: 'the throttled scan did not run');
    });

    test('a scan that left a folder to retry never makes the next one wait', () async {
      final (nb, a, _) = await world();
      final text = pageText(a);
      await nb.delete(a);
      File('${pages.path}/$a.canvas').writeAsStringSync(text);
      nb.dispose();
      opened.remove(nb);
      final source = trashFiles().single;
      Notebook.placeholderMarksForTest = {fileStamp(source.path)!};
      Notebook.unhydratableForTest = {fileStamp(source.path)!};
      final again = make();
      await again.load(); // the source can't be read: to be retried
      expect(live(a, 1).existsSync(), isFalse);
      Notebook.placeholderMarksForTest = {};
      Notebook.unhydratableForTest = {};
      await again.checkFolders(); // at once, not after the pause
      await putBack(again, a, () => live(a, 1).existsSync(), what: 'the put-back at the next check');
    });

    test('a page whose location is away during a slow listing: back at the next check, it is put back', () async {
      final nb = make();
      await nb.load();
      final folder = Directory('${root.path}/Work')..createSync();
      final binder = await nb.addBinder(folder.path);
      final b = await nb.createPage(binderPath: binder.path);
      await nb.flush();
      giveAssets(b, 1, dir: folder);
      final text = File('${folder.path}/$b.canvas').readAsStringSync();
      await nb.delete(b);
      File('${folder.path}/$b.canvas').writeAsStringSync(text); // the page is back
      nb.dispose();
      opened.remove(nb);
      await userMove(folder, awayFrom(folder.path));
      final again = make();
      await again.load(); // the location is away: the scan can't put it back, and says it has more to do
      expect(Directory('${root.path}/Work-away/${assetsFolderName(b)}').existsSync(), isFalse);
      await userMove(Directory(awayFrom(folder.path)), folder.path);
      await again.checkFolders();
      await putBack(again, b, () => live(b, 1, folder).existsSync(), what: 'the put-back once the location is back');
    });

    test('a listed page whose location goes away during a slow scan: back at the next check, it is put back', () async {
      final nb = make();
      await nb.load();
      final folder = Directory('${root.path}/Work')..createSync();
      final binder = await nb.addBinder(folder.path);
      final b = await nb.createPage(binderPath: binder.path);
      await nb.flush();
      final batch = Directory('${trashDir().path}/other')..createSync(recursive: true);
      final aside = Directory('${batch.path}/${assetsFolderName(b)}')..createSync();
      File('${aside.path}/${hashName(3)}').writeAsBytesSync(bytesOf(3));
      await userMove(folder, awayFrom(folder.path));
      await nb.checkFolders(); // the location is away; its page is still listed
      expect(File('${aside.path}/${hashName(3)}').existsSync(), isTrue, reason: 'nothing was put back');
      await userMove(Directory(awayFrom(folder.path)), folder.path);
      await nb.checkFolders();
      await putBack(nb, b, () => live(b, 3, folder).existsSync(), what: 'the put-back once the location is back');
    });
  });

  group('9. scope', () {
    test('guard: another device\'s in-place set-aside, its page listed and no record, is never touched', () async {
      final (nb, a, _) = await world();
      final aside = Directory('${pages.path}/$a.deleted-0123456789ab.assets')..createSync();
      File('${aside.path}/${hashName(1)}').writeAsBytesSync(bytesOf(1));
      Directory('${pages.path}/${assetsFolderName(a)}').deleteSync(recursive: true);
      nb.dispose();
      opened.remove(nb);
      final again = make();
      await again.load();
      await again.checkFolders();
      await quiet();
      expect(aside.existsSync(), isTrue);
      expect(File('${aside.path}/${hashName(1)}').readAsBytesSync(), bytesOf(1));
      expect(live(a, 1).existsSync(), isFalse);
    });

    test('guard: this device\'s own in-place set-aside is not touched after a restart', () async {
      final (nb, a, _) = await world();
      Notebook.forceCopyMoveForTest = true;
      final deleted = await nb.delete(a);
      Notebook.forceCopyMoveForTest = false;
      refuseMoves();
      await undoFails(nb, deleted);
      clear();
      final aside = inPlace(a).single;
      nb.dispose();
      opened.remove(nb);
      final again = make();
      await again.load();
      await again.checkFolders();
      await quiet();
      expect(File('${aside.path}/${hashName(1)}').readAsBytesSync(), bytesOf(1));
      expect(live(a, 1).existsSync(), isFalse);
    });

    test('guard: a pending delete\'s own set-aside is not touched, even once a file lists the page', () async {
      final (nb, a, _) = await world();
      final text = pageText(a);
      final deleted = await nb.delete(a);
      File('${pages.path}/$a.canvas').writeAsStringSync(text);
      await nb.checkFile('${pages.path}/$a.canvas');
      await nb.checkFolders();
      await quiet();
      expect(trashFiles(), hasLength(1), reason: 'the delete may still be undone');
      expect(nb.isPendingDelete(deleted), isTrue);
    });
  });

  group('10. Undo puts back at once', () {
    test('guard: <id>.assets is beside the page as soon as undoDelete returns, before any check', () async {
      final (nb, a, _) = await world(files: 2);
      final deleted = await nb.delete(a);
      await nb.undoDelete(deleted);
      expect(live(a, 1).readAsBytesSync(), bytesOf(1));
      expect(live(a, 2).readAsBytesSync(), bytesOf(2));
      expect(trashFiles(), isEmpty);
    });
  });

  group('putBackEnd', () {
    late Directory from;
    late Directory to;
    setUp(() {
      from = Directory('${root.path}/from')..createSync();
      to = Directory('${root.path}/to')..createSync();
    });

    test('the end state of each kind of file', () async {
      expect(await putBackEnd(from, to), PutBackEnd.empty);
      File('${from.path}/${hashName(1)}').writeAsBytesSync(bytesOf(1));
      expect(await putBackEnd(from, to), PutBackEnd.retry, reason: 'missing target');
      File('${to.path}/${hashName(1)}').writeAsBytesSync(bytesOf(1));
      expect(await putBackEnd(from, to), PutBackEnd.done);
      File('${from.path}/notes.txt').writeAsStringSync('mine');
      File('${to.path}/notes.txt').writeAsStringSync('theirs');
      expect(await putBackEnd(from, to), PutBackEnd.differing);
      expect(await putBackEnd(from, to, isPlaceholder: (p) => p.endsWith('notes.txt')), PutBackEnd.retry, reason: 'not downloaded');
      File('${to.path}/notes.txt').writeAsStringSync('mine');
      expect(await putBackEnd(from, to), PutBackEnd.done);
      File('${from.path}/x.bin.1-2.tmp').writeAsStringSync('x');
      expect(await putBackEnd(from, to), PutBackEnd.retry, reason: 'a leftover with no target');
    });

    test('a damaged hash-named target is a verified difference only when the source is damaged too', () async {
      File('${from.path}/${hashName(1)}').writeAsBytesSync(bytesOf(1));
      File('${to.path}/${hashName(1)}').writeAsBytesSync(bytesOf(2));
      expect(await putBackEnd(from, to), PutBackEnd.retry, reason: 'the source holds the hash: a put-back repairs the target');
      File('${from.path}/${hashName(1)}').writeAsBytesSync(bytesOf(3));
      expect(await putBackEnd(from, to), PutBackEnd.differing, reason: 'the source was read and is damaged');
    });
  });
}
