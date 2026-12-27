// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Two rules for the kept entries of a page, where both apply. An entry goes only while the
// one that has its edits is read again and still waits. A newer entry never goes before the
// older one that it was made over, which would bring back what the newer one removed.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/recovery_store.dart';
import 'package:noted/src/save_trouble.dart';
import 'package:noted_core/noted_core.dart';

import 'support/stop_store.dart';
import 'support/trouble_world.dart';

/// Stops the first read of a page after a save.
class _Store extends StopStore {
  _Store(super.directory);

  Future<void> Function()? readBack;

  @override
  Future<String> readText(String pageId) async {
    await readBack?.call();
    return super.readText(pageId);
  }
}

BoxRecord _box(String id, double y) => BoxRecord.create(
  id: id,
  typeId: 'test.other',
  dataVersion: 1,
  bounds: Bounds(300, y, 100, 40),
  data: RawJson.encode({'n': 1}),
  snapshotText: id,
  rev: 'r-$id',
);

void main() {
  late TroubleWorld w;
  setUp(() async {
    w = TroubleWorld();
    await w.init();
  });
  tearDown(() => w.dispose());

  Map<String, dynamic> json(File f) => jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
  String pageOf(File f) => json(f)['page'] as String;
  bool isIn(Directory d, File f) => '${json(f)['folder']}'.split(RegExp(r'[\\/]')).last == d.path.split(RegExp(r'[\\/]')).last;
  List<File> entriesIn(Directory d) => [for (final f in w.recFiles()) if (isIn(d, f)) f];

  // A page that is listed in `pages` and is not open.
  Future<(Notebook, String, String)> closed() async {
    final nb = w.make();
    await nb.load();
    final id = nb.currentId!;
    await nb.flush();
    final text = w.pageFile(id).readAsStringSync();
    await nb.addStandaloneFolder(w.other.path);
    await nb.createPage();
    return (nb, id, text);
  }

  test('a copy that was kept before an older entry that stays does not stand for the newer one', () async {
    final (nb, id, text) = await closed();
    final page = readPage(text), over = page.insertNode(_box('removed-since', 300));
    final s = RecoveryStore(w.rec);
    final t = DateTime.utc(2026);
    DateTime at(int m) => t.add(Duration(minutes: m));
    final newer = over.removeNode('removed-since').insertNode(_box('newer', 400));
    await s.write(folder: w.other.path, page: over, baseText: text, time: at(1), freshSlot: true);
    await s.write(folder: w.other.path, page: newer, baseText: writePage(over), time: at(2), freshSlot: true);
    await s.write(folder: w.pages.path, page: newer, baseText: writePage(over), time: at(0), freshSlot: true);
    await nb.refreshRecoveryIndexForTest();
    w.storeFor(w.pages).failWith = accessDenied();
    nb.recoveryStoreForTest!.hook = (p) async {
      if (p == 'write') throw const FileSystemException('the older one can not be moved now');
    };
    await nb.recoverNowForTest();
    expect(entriesIn(w.other).map(pageOf), containsAll([contains('removed-since'), contains('newer')]), reason: 'the older one stays, and so does the newer one');
    nb.recoveryStoreForTest!.hook = null;
    w.storeFor(w.pages).failWith = null;
    for (var i = 0; i < 4; i++) {
      await nb.recoverNowForTest();
    }
    final now = w.pageFile(id).readAsStringSync();
    expect(now, contains('newer'));
    expect(readPage(now).node('removed-since'), isNull, reason: 'removed after it was made');
    expect(w.recFiles(), isEmpty);
  });

  for (final fails in ['the entry that has the edits is gone', 'neither can be marked done']) {
    test('a closed keep with two older entries, the first can not be deleted and $fails: both stay', () async {
      final (nb, _, text) = await closed();
      final page = readPage(text);
      final s = RecoveryStore(w.rec);
      final t = DateTime.utc(2026);
      final slot = await s.write(folder: w.pages.path, page: page.insertNode(_box('one', 100)), baseText: text, time: t);
      final two = page.insertNode(_box('two', 200));
      final older = await s.write(folder: w.pages.path, page: two, baseText: text, time: t.add(const Duration(minutes: 1)), freshSlot: true);
      final newer = await s.write(folder: w.pages.path, page: two.insertNode(_box('three', 300)), baseText: writePage(two), time: t.add(const Duration(minutes: 2)), freshSlot: true);
      final was = [older.file.readAsStringSync(), newer.file.readAsStringSync()];
      await nb.refreshRecoveryIndexForTest();
      var deletes = 0;
      final gone = fails.startsWith('the entry');
      nb.recoveryStoreForTest!.hook = (p) async {
        if (p == 'mark-landed' && !gone) throw accessDenied();
        if (p != 'delete' || deletes++ > 0) return;
        if (gone) slot.file.deleteSync();
        throw accessDenied();
      };
      final out = await nb.keepClosedForTest(page.insertNode(_box('four', 400)), page, w.pages.path);
      expect(out.safe, !gone);
      expect([older.file, newer.file].map((f) => f.existsSync() ? f.readAsStringSync() : null), was, reason: 'the newer one never goes alone');
      expect(nb.recoveryStoreForTest!.landedEntries, gone ? isEmpty : hasLength(2), reason: 'marked only while the edits are kept');
    });
  }

  // While a save hangs in the drive, what it is writing and what was typed since are two
  // entries: the second alone would undo the first.
  test('a keep beside the entry of a save that hangs is not reported while that entry is gone', () async {
    final store = StopStore(w.pages);
    w.stores[w.pages.path] = store;
    final nb = w.make();
    await w.editedPage(nb);
    debugAfterMoveAside = (_) => store.pause(Stop.publish);
    addTearDown(() {
      debugAfterMoveAside = null;
      store.at = null;
      if (!store.returns.isCompleted) store.returns.complete();
    });
    store.at = Stop.publish;
    nb.current!.updateMeta(nb.current!.page.meta.withTitle('First'));
    final saving = nb.flush().then<void>((_) {}, onError: (Object _) {});
    await until(() => store.waiting > 0, what: 'the save to hang');
    await until(() => w.recFiles().length == 1, what: 'its edits to be kept');
    final rec = nb.recoveryStoreForTest!;
    rec.hook = (p) async {
      if (p != 'tmp-written') return;
      rec.hook = null;
      w.recFiles().single.deleteSync(); // another program
    };
    nb.current!.updateMeta(nb.current!.page.meta.withTitle('Second'));
    unawaited(nb.flush().then<void>((_) {}, onError: (Object _) {}));
    await until(() => rec.hook == null && nb.trouble.kind == TroubleKind.recoveryFailing, what: 'the keep to say that it failed');
    unawaited(nb.flush().then<void>((_) {}, onError: (Object _) {}));
    await until(() => w.recFiles().length == 2, what: 'both to be kept again');
    expect(w.recFiles().map(pageOf), unorderedEquals([contains('First'), contains('Second')]));
    store.at = null;
    store.returns.complete();
    await saving;
  });

  // The open page, whose save landed: what was kept before it is not let go of yet.
  Future<(Notebook, String, Completer<void>)> landing() async {
    final store = _Store(w.pages);
    w.stores[w.pages.path] = store;
    final nb = w.make();
    final id = await w.editedPage(nb);
    await nb.addStandaloneFolder(w.other.path);
    nb.current!.createBoxAt(const Bounds(200, 200, 0, 0));
    store.failWith = accessDenied();
    await nb.flush();
    expect(w.recFiles(), hasLength(1), reason: 'set-up');
    store.failWith = null;
    final gate = Completer<void>();
    addTearDown(() => gate.isCompleted ? null : gate.complete());
    var stopped = false;
    store.readBack = () async {
      stopped = true;
      await gate.future;
    };
    final saving = nb.retrySave();
    await until(() => stopped, what: 'the look at the saved page');
    await saving;
    store.readBack = null;
    return (nb, id, gate);
  }

  test('a page moved right after a save: the copy of its kept entry says that the edits landed', () async {
    final (nb, id, gate) = await landing();
    List<Object?>? marks;
    nb.syncHook = (p, _) async {
      if (p == 'move-rekeyed') marks = [for (final f in entriesIn(w.other)) json(f)['landed']];
    };
    await nb.moveToFolder(id, w.other.path);
    expect(marks, [isNotNull], reason: 'or a start would merge it again');
    gate.complete();
  });

  test('an entry whose edits a save landed does not stand for the same one that waits for another folder', () async {
    final (nb, id, gate) = await landing();
    final own = nb.recoveryStoreForTest!.entriesOfPage(id).single;
    gate.completeError(const FileSystemException('the saved page can not be read just now'));
    await until(() => nb.inFlightForTest == null, what: 'the look at the page to end');
    await nb.createPage();
    await RecoveryStore(w.rec).write(folder: w.other.path, page: own.page, baseText: own.baseText, time: own.time.subtract(const Duration(minutes: 1)));
    await nb.refreshRecoveryIndexForTest();
    List<bool>? waiting;
    nb.recoveryStoreForTest!.hook = (p) async {
      if (p != 'delete' || waiting != null) return;
      waiting = [for (final f in entriesIn(w.pages)) if (DateTime.parse('${json(f)['time']}') != own.time) json(f)['landed'] == null];
    };
    await nb.recoverNowForTest();
    expect(waiting, [isTrue], reason: 'one that waits has the edits when the other goes');
    nb.recoveryStoreForTest!.hook = null;
  });
}
