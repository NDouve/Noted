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
    var ended = false;
    final work = nb.delete(page).whenComplete(() => ended = true);
    await Future<void>.delayed(const Duration(seconds: 1));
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
}
