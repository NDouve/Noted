// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A page is deleted while a save of it hangs in its write (found by seed 1516 of
// hung_save_model_test). The delete waits for that save, takes the file it left with it,
// and Undo gives the page back as it was last on screen. A file that another device
// wrote is never deleted.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';

import 'support/stop_store.dart';
import 'support/trouble_world.dart';

// Runs a step of another device around the deletes of a page file.
class _Store extends StopStore {
  _Store(super.directory);
  void Function()? afterDelete, beforeSecondDelete;
  int _deletes = 0;

  /// How many reads found no page file.
  int missing = 0;

  @override
  Future<String> readText(String pageId) async {
    try {
      return await super.readText(pageId);
    } on PathNotFoundException {
      missing++;
      rethrow;
    }
  }

  /// Runs once, right after the save that put a page of this many boxes in its file.
  (int, void Function())? afterSaveOf;

  @override
  Future<ReplaceResult> saveIfUnchanged(
    NotedPage page,
    String? expectedText, {
    void Function()? beforeMoveAside,
    void Function()? afterRead,
    void Function()? beforePublish,
    void Function()? beforeRestore,
    void Function(FileStamp?)? onPublishStamp,
    Future<void> Function(String path)? beforeAsideDelete,
    Future<void> Function(String path)? beforeFinalCheck,
    Future<void> Function(String path)? afterFinalRead,
    bool Function()? stillAllowed,
    bool Function()? stillRedundant,
    CoordinationCheck? expect,
  }) async {
    final r = await super.saveIfUnchanged(
      page,
      expectedText,
      beforeMoveAside: beforeMoveAside,
      afterRead: afterRead,
      beforePublish: beforePublish,
      beforeRestore: beforeRestore,
      onPublishStamp: onPublishStamp,
      beforeAsideDelete: beforeAsideDelete,
      beforeFinalCheck: beforeFinalCheck,
      afterFinalRead: afterFinalRead,
      stillAllowed: stillAllowed,
      stillRedundant: stillRedundant,
      expect: expect,
    );
    if (afterSaveOf case (final n, final run) when r.replaced && page.nodes.length == n) {
      afterSaveOf = null;
      run();
    }
    return r;
  }

  @override
  Future<DeleteResult> deleteIfUnchanged(
    String pageId,
    String expectedText, {
    void Function()? beforeMoveAside,
    void Function()? afterRead,
    Future<void> Function()? beforeDelete,
    void Function()? beforeRestore,
    void Function(FileStamp?)? onPublishStamp,
    Future<void> Function(String path)? beforeAsideDelete,
    Future<void> Function(String path)? beforeFinalCheck,
    Future<void> Function(String path)? afterFinalRead,
    CoordinationCheck? expect,
  }) async {
    if (++_deletes == 2) beforeSecondDelete?.call();
    final r = await super.deleteIfUnchanged(
      pageId,
      expectedText,
      beforeMoveAside: beforeMoveAside,
      afterRead: afterRead,
      beforeDelete: beforeDelete,
      beforeRestore: beforeRestore,
      beforeAsideDelete: beforeAsideDelete,
      beforeFinalCheck: beforeFinalCheck,
      afterFinalRead: afterFinalRead,
      expect: expect,
    );
    if (_deletes == 1) afterDelete?.call();
    return r;
  }
}

void main() {
  late TroubleWorld w;
  late _Store store;
  late Notebook nb;
  late String page;

  setUp(() async {
    w = TroubleWorld();
    await w.init();
    w.stores[w.pages.path] = store = _Store(w.pages);
    nb = w.make();
    nb.questioner = (q, title) async => true;
    await nb.load();
    await nb.createPage();
    page = await nb.createPage();
    await nb.flush();
  });

  tearDown(() async {
    store.at = null;
    if (!store.returns.isCompleted) store.returns.complete();
    await w.dispose();
  });

  File file() => w.pageFile(page);
  Set<double> boxes([String? text]) => {
    for (final b in readPage(text ?? file().readAsStringSync()).nodes.whereType<BoxRecord>()) b.bounds.y,
  };
  String add(double y) {
    final before = {for (final n in nb.current!.page.nodes) n.id};
    nb.current!.createBoxAt(Bounds(40, y, 0, 0));
    final c = nb.current!;
    if (c.editingId case final id?) c.setEditing(id, false);
    return c.page.nodes.firstWhere((n) => !before.contains(n.id)).id;
  }

  // Box 100 is being saved, and that hangs; [then], and the page is deleted.
  Future<DeletedPages> deleteDuring(void Function(String box) then, {void Function()? meanwhile, bool fails = false}) async {
    add(10);
    await nb.flush();
    store.stopAt(nb, Stop.write);
    final box = add(100);
    unawaited(nb.flush().then<void>((_) {}, onError: (Object _) {}));
    await until(() => store.waiting > 0, what: 'the save to hang');
    then(box);
    var ended = false, atFile = false;
    nb.syncHook = (point, _) async => atFile |= point == 'delete-before-unlink';
    final work = nb.delete(page).whenComplete(() => ended = true);
    await until(() => atFile, what: 'the delete to get to the file');
    // no-fixed-wait: a negative check, the delete is still not done while the save hangs
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect((ended, file().existsSync()), (false, true), reason: 'it waits for the save');
    meanwhile?.call();
    store.at = null;
    fails ? store.returns.completeError(const FileSystemException('the drive is gone')) : store.returns.complete();
    return work;
  }

  Future<void> goneAndBack(DeletedPages d, Set<double> want) async {
    expect((d.pages.length, d.keptNote), (1, null));
    await nb.checkFolders();
    await until(() => nb.inFlightForTest == null, what: 'the save to end');
    expect(file().existsSync(), isFalse);
    expect(nb.recoveryStoreForTest!.entriesOfPage(page).where(nb.isKeptEdit), isEmpty);
    await nb.undoDelete(d);
    expect(boxes(), want);
    nb.discardDeleted(await nb.delete(page));
    w.crash(nb);
    nb = w.make();
    await nb.load();
    await nb.checkFolders();
    expect(file().existsSync(), isFalse, reason: 'nor does it come back at the next start');
  }

  for (final fails in [false, true]) {
    group(fails ? 'the save fails:' : 'the save lands:', () {
      test('nothing was changed since', () async => goneAndBack(await deleteDuring((_) {}, fails: fails), {10, 100}));
      test('a box was removed since', () async => goneAndBack(await deleteDuring((b) => nb.current!.delete(b), fails: fails), {10}));
      test('a box was added since', () async => goneAndBack(await deleteDuring((_) => add(200), fails: fails), {10, 100, 200}));
    });
  }

  test('another device writes the file meanwhile: it stays, with that text', () async {
    final d = await deleteDuring((_) {}, meanwhile: () {
      final p = readPage(file().readAsStringSync());
      file().writeAsStringSync(writePage(p.withMeta(p.meta.withTitle('from another device'))));
    });
    expect(d.pages, isEmpty);
    expect(d.keptNote, contains('another device'));
    expect(file().readAsStringSync(), contains('from another device'));
  });

  for (final n in [1, 2]) {
    test('another device writes over the late save, ${n == 1 ? 'before the delete looks again' : 'right before the file goes'}: it stays', () async {
      late String theirs;
      void write() {
        final p = readPage(file().readAsStringSync());
        expect(boxes(), {10, 100}, reason: 'the save landed first');
        file().writeAsStringSync(theirs = writePage(p.withMeta(p.meta.withTitle('from another device'))));
      }

      n == 1 ? store.afterDelete = write : store.beforeSecondDelete = write;
      final d = await deleteDuring((_) {});
      expect(d.pages, isEmpty);
      expect(file().readAsStringSync(), theirs);
    });
  }

  // The page's old file is aside while its save hangs, so the delete is refused. Recovery is
  // slow at letting go of the edits of the first save that lands then, when the second one
  // lands and the page is shown again. Seeds 1516, 1639 and 1743 of hung_save_model_test,
  // which always run, are of this kind.
  for (final elsewhere in [false, true]) {
    test('the delete is refused${elsewhere ? ', and another device changes another box' : ''}: the box removed before it stays removed', () async {
      add(10);
      add(20);
      await nb.flush();
      debugAfterMoveAside = (_) => store.pause(Stop.publish);
      addTearDown(() => debugAfterMoveAside = null);
      store.at = Stop.publish;
      final box = add(100);
      final saving = nb.flush().then<void>((_) {}, onError: (Object _) {});
      await until(() => store.waiting > 0, what: 'the save to hang');
      await until(() => nb.recoveryStoreForTest!.entriesOfPage(page).isNotEmpty, what: 'the edits to be kept');
      nb.current!.delete(box);
      var over = false;
      store.missing = 0;
      final refused = expectLater(nb.delete(page), throwsA(isA<NotebookException>())).whenComplete(() => over = true);
      await until(() => nb.recoveryStoreForTest!.entriesOfPage(page).length == 2, what: 'the removal to be kept');
      await until(() => store.missing > 0, what: 'the delete to find no file');
      if (elsewhere) {
        store.afterSaveOf = (2, () {
          final p = readPage(file().readAsStringSync());
          final b = p.nodes.whereType<BoxRecord>().firstWhere((b) => b.bounds.y == 20);
          file().writeAsStringSync(writePage(p.replaceNode(b.withBounds(Bounds(300, 25, b.bounds.width, b.bounds.height)))));
        });
      }
      final gate = Completer<void>();
      addTearDown(() => gate.isCompleted ? null : gate.complete());
      var letting = false;
      nb.recoveryStoreForTest!.hook = (point) async {
        if (point != 'delete' || gate.isCompleted) return;
        letting = true;
        await gate.future;
      };
      store.at = null;
      store.returns.complete();
      await saving;
      await until(() => letting, what: 'recovery to let go of the first save');
      // The page is shown again, or that waits for recovery; then what is kept is replayed.
      Future<void> atMost(Future<void> f) => Future.any([f, Future<void>.delayed(const Duration(seconds: 2))]);
      await atMost(refused);
      await atMost(nb.recoverNowForTest());
      gate.complete();
      await until(() => over, what: 'the delete to be refused');
      await refused;
      await until(() => nb.inFlightForTest == null, what: 'the work to end');
      await nb.recoverNowForTest();
      final want = {10, elsewhere ? 25 : 20};
      expect(boxes(), want);
      expect(nb.recoveryStoreForTest!.entriesOfPage(page).where(nb.isKeptEdit), isEmpty);
      w.crash(nb);
      nb = w.make();
      await nb.load();
      await nb.checkFolders();
      expect(boxes(), want, reason: 'nor at the next start');
    }, skip: elsewhere ? 'the edits of the first save are put back from its text (0156), with the box: open' : null);
  }
}
