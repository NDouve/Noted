// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Saves, deletes, Undo and an added binder on a drive that doesn't answer (0316,
// C-4, part C). The silent drive is a question that doesn't complete; its folder
// works, so a look at a file that wasn't asked for is seen.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart' show buildModules;
import 'package:noted/src/drive_gate.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/save_trouble.dart';
import 'package:noted_core/noted_core.dart';

import 'support/counting_io.dart';
import 'support/notebook_folder.dart';
import 'support/real_io.dart';
import 'support/same_path.dart';
import 'sync_race_test.dart' show CountingStore;

/// Every question that doesn't block, on [folder] or in it, waits while [hangs].
base class _HungDrive extends IOOverrides {
  _HungDrive(this.folder);
  final String folder;
  bool hangs = false;
  final List<String> asked = [];
  final Completer<void> _back = Completer();

  void answer() {
    hangs = false;
    _back.complete();
  }

  @override
  Future<FileSystemEntityType> fseGetType(String path, bool links) async {
    if (hangs && pathKey(path).startsWith(pathKey(folder))) {
      asked.add(path);
      await _back.future;
    }
    return super.fseGetType(path, links);
  }
}

void main() {
  const limit = Duration(milliseconds: 60);
  late Directory root;
  late String work; // a binder on the drive that falls silent
  late IoLog io;
  late CountingStore store; // of [work]
  late List<String> looks; // the page files looked at
  late List<String> asked;
  late bool silent;
  late Map<String, Completer<Object?>> open;
  void Function()? onAsk; // runs at each question about [work]

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_drive_save');
    await Directory('${root.path}/pages').create();
    work = (await Directory('${root.path}/drive/Work').create(recursive: true))
        .path;
    io = IoLog();
    looks = [];
    asked = [];
    open = {};
    silent = false;
    onAsk = null;
  });

  tearDown(() async {
    for (final nb in notebooksIn(root)) {
      nb.dispose();
    }
    await deleteTestFolder(root);
  });

  Notebook make({bool recovery = true}) {
    final nb = Notebook(
      PageStore(Directory('${root.path}/pages')),
      buildModules(),
      saveDelay: const Duration(hours: 1),
      leaveSaveLimit: const Duration(milliseconds: 200),
      bindersFile: File('${root.path}/app/binders.json'),
      recoveryDirectory: recovery
          ? Directory('${root.path}/app/recovery')
          : null,
      folderCheckInterval: Duration.zero,
      storeFactory: (d) =>
          samePath(d.path, work) ? store = CountingStore(d) : PageStore(d),
    );
    nb.driveGateForTest.limit = limit;
    return nb;
  }

  void setGate(Notebook nb) {
    nb.driveGateForTest.question = (f) {
      if (!samePath(f, work)) return Future.value();
      asked.add(f);
      final hangs = silent;
      onAsk?.call();
      return hangs ? (open[f] ??= Completer<Object?>()).future : Future.value();
    };
    nb.syncHook = (point, path) async {
      if (point == 'check-start') looks.add(path);
    };
  }

  void answer() {
    silent = false;
    onAsk = null;
    open.remove(open.keys.single)!.complete(null);
  }

  String pathOf(String id) => '$work/$id.canvas';
  bool lookedAt(String path) => looks.any((p) => samePath(p, path));
  NotedPage onDisk(String id) => readPage(File(pathOf(id)).readAsStringSync());
  // The boxes in its file; it is briefly absent while it is replaced.
  int? boxesNow(String id) {
    try {
      return onDisk(id).nodes.length;
    } on PathNotFoundException {
      return null;
    }
  }

  int boxes(Notebook nb) => nb.current!.page.nodes.length;
  void addBox(Notebook nb) =>
      nb.current!.createBoxAt(Bounds(40, 100.0 * boxes(nb), 0, 0));

  // Page [id] with another title, as another device saves it.
  String retitled(String id, String title) {
    final page = onDisk(id);
    return writePage(page.withMeta(page.meta.withTitle(title)));
  }

  String? titleOf(Notebook nb, String id) =>
      nb.binders.map((b) => b.tree[id]).nonNulls.firstOrNull?.title;

  // The binder on the drive with a page `top` and its subpages [subs], all
  // closed: a page in the default folder is open.
  Future<({Notebook nb, String own, String top, List<String> subs})> world({
    int subs = 0,
    bool recovery = true,
  }) async {
    final nb = make(recovery: recovery);
    await nb.load();
    final own = nb.currentId!;
    await nb.addBinder(work);
    final top = await nb.createPage(binderPath: work);
    final under = [
      for (var i = 0; i < subs; i++) await nb.createPage(parentId: top),
    ];
    await nb.open(own);
    await nb.flush();
    await settleNotebooks(notebooks: [nb]);
    setGate(nb);
    looks.clear();
    io.blocking.clear();
    return (nb: nb, own: own, top: top, subs: under);
  }

  test(
    'ten saves, and three pages opened, on a silent drive: one question',
    () async {
      final drive = _HungDrive(work);
      await IOOverrides.runWithIOOverrides(() async {
        final w = await world(subs: 2);
        w.nb.driveGateForTest.question = DriveGate().question;
        await w.nb.open(w.top);
        drive.hangs = true;
        final waits = <Future<void>>[];
        for (var i = 0; i < 10; i++) {
          addBox(w.nb);
          waits.add(w.nb.flush());
        }
        await realIoUntil(
          () => drive.asked.isNotEmpty,
          'the first save to ask',
        );
        for (final id in [...w.subs, w.top]) {
          waits.add(w.nb.open(id).catchError((Object _) {}));
          await realIoUntil(() => w.nb.current == null, 'the page to close');
          // no-fixed-wait: time for more questions, of which there are none
          await realIoPause(100);
        }
        expect(drive.asked, hasLength(1));
        drive.answer();
        await Future.wait(waits);
        await realIoUntil(() => w.nb.currentId == w.top, 'the page to open');
        await realIoUntil(() => boxesNow(w.top) == 10, 'the boxes to be saved');
      }, drive);
    },
  );

  test('a save that hangs after its question: a tick makes no call that blocks, and runs once the save is back', () async {
    await countingIo(io, () async {
      final w = await world();
      await w.nb.open(w.top);
      await w.nb.folderTickForTest();
      await w.nb.inboxTickForTest();
      expect(io.blockingIn(work), isNotEmpty, reason: 'set-up: a tick blocks');
      final hold = Completer<void>(), at = Completer<void>();
      store.beforeReplaceOnce = () {
        at.complete();
        return hold.future;
      };
      addBox(w.nb);
      final save = w.nb.flush();
      await at.future;
      final waited = Stopwatch()..start();
      await realIoUntil(
        () => waited.elapsed > limit * 4,
        'the save to be late',
      );
      io.blocking.clear();
      io.clear();
      var ticks = 0;
      unawaited(w.nb.folderTickForTest().then((_) => ticks++));
      unawaited(w.nb.inboxTickForTest().then((_) => ticks++));
      waited.reset();
      await realIoUntil(
        () => ticks == 2 || waited.elapsed > const Duration(seconds: 1),
        'the ticks to be put off',
      );
      expect(io.blockingIn(work), isEmpty);
      expect(ticks, 2, reason: 'put off, not waiting');

      hold.complete();
      await save;
      expect(onDisk(w.top).nodes, hasLength(1));
      await realIoUntil(
        () => io.existsChecks('${root.path}/pages') > 0,
        'the tick that was put off',
      );
      await realIoUntil(
        () => io.blockingIn(work).isNotEmpty,
        'the inbox that was put off',
      );
    });
  });

  test('a page changed elsewhere while it is deleted, on a drive that falls silent: kept, and read once it answers', () async {
    final w = await world(subs: 1);
    final theirs = retitled(w.top, 'Theirs');
    store.beforeDeleteOnce = () {
      File(pathOf(w.top)).writeAsStringSync(theirs);
      silent = true;
    };
    await w.nb.delete(w.top);
    expect(File(pathOf(w.subs.single)).existsSync(), isFalse);
    expect(File(pathOf(w.top)).readAsStringSync(), theirs);
    expect(lookedAt(pathOf(w.top)), isFalse);
    answer();
    await realIoUntil(() => titleOf(w.nb, w.top) == 'Theirs', 'its new title');
  });

  test('the same in a delete that then fails', () async {
    final w = await world(subs: 1);
    final theirs = retitled(w.top, 'Theirs');
    store
      ..failDelete.add(w.subs.single)
      ..beforeDeleteOnce = () {
        File(pathOf(w.top)).writeAsStringSync(theirs);
        silent = true;
      };
    await expectLater(w.nb.delete(w.top), throwsA(anything));
    expect(lookedAt(pathOf(w.top)), isFalse);
    answer();
    await realIoUntil(() => titleOf(w.nb, w.top) == 'Theirs', 'its new title');
  });

  test('a file that appears where a failed delete puts its page back, on a silent drive: read once it answers', () async {
    final w = await world(subs: 1);
    final theirs = retitled(w.top, 'Theirs');
    store
      ..failDelete.add(w.subs.single)
      ..onFailDelete = () {
        File(pathOf(w.top)).writeAsStringSync(theirs);
        silent = true;
      };
    await expectLater(w.nb.delete(w.top), throwsA(anything));
    expect(lookedAt(pathOf(w.top)), isFalse);
    answer();
    await realIoUntil(() => lookedAt(pathOf(w.top)), 'the look at the file');
    await realIoUntil(() => titleOf(w.nb, w.top) != null, 'the page');
  });

  test('a version that lands over the page a failed delete put back, on a silent drive: read once it answers', () async {
    final w = await world(subs: 1);
    final theirs = retitled(w.top, 'Theirs');
    store
      ..failDelete.add(w.subs.single)
      ..afterNewText = () {
        File(pathOf(w.top)).writeAsStringSync(theirs);
        silent = true;
      };
    await expectLater(w.nb.delete(w.top), throwsA(anything));
    expect(silent, isTrue, reason: 'set-up: the page was put back');
    expect(lookedAt(pathOf(w.top)), isFalse);
    answer();
    await realIoUntil(() => titleOf(w.nb, w.top) == 'Theirs', 'its new title');
  });

  test('Undo of a delete with another file in its place, on a silent drive: both versions stay, and are read once it answers', () async {
    final w = await world();
    final theirs = retitled(w.top, 'Theirs');
    final deleted = await w.nb.delete(w.top);
    File(pathOf(w.top)).writeAsStringSync(theirs);
    looks.clear();
    final hook = w.nb.syncHook!;
    w.nb.syncHook = (point, path) async {
      if (point == 'undo-copy-before-publish') silent = true;
      await hook(point, path);
    };
    await w.nb.undoDelete(deleted).catchError((Object _) {});
    expect(silent, isTrue, reason: 'set-up: the copy went out');
    expect(File(pathOf(w.top)).readAsStringSync(), theirs);
    final copy = Directory(work)
        .listSync()
        .where(
          (f) => f.path.endsWith('.canvas') && !samePath(f.path, pathOf(w.top)),
        )
        .single;
    expect(looks, isEmpty);
    answer();
    await realIoUntil(() => titleOf(w.nb, w.top) != null, 'the page');
    await realIoUntil(() => !copy.existsSync(), 'the copy to be merged');
  });

  group('a binder is added, and its drive falls silent', () {
    // A binder folder with a page that this notebook never listed.
    Future<({Notebook nb, String page})> added() async {
      final maker = make();
      await maker.load();
      await maker.addBinder(work);
      final page = await maker.createPage(binderPath: work);
      await maker.flush();
      await maker.removeBinder(work);
      await settleNotebooks(notebooks: [maker]);
      setGate(maker);
      looks.clear();
      asked.clear();
      return (nb: maker, page: page);
    }

    // [change] lands between the scan and the look after it, which asks first.
    for (final (name, question) in [
      ('before it is looked at again', 1),
      ('between that look and its pages', 2),
    ]) {
      test('$name: what changed meanwhile is read once it answers', () async {
        final a = await added();
        if (question == 1) {
          // A conflict copy the scan finds waits too.
          File(pathOf(a.page)).copySync('$work/${a.page}-PC.canvas');
        }
        final theirs = retitled(a.page, 'Theirs');
        var n = 0;
        onAsk = () {
          if (++n == 1) File(pathOf(a.page)).writeAsStringSync(theirs);
          silent = n >= question - 1;
        };
        silent = question == 1;
        await a.nb.addBinder(work);
        expect(titleOf(a.nb, a.page), isNot('Theirs'));
        expect(looks, isEmpty);
        answer();
        await realIoUntil(
          () => titleOf(a.nb, a.page) == 'Theirs',
          'the change to be read',
        );
      });
    }
  });

  test('a chosen file on a drive that falls silent in a folder check is left for the next one', () async {
    final w = await world();
    final text = File(pathOf(w.top)).readAsStringSync();
    final chosen = File('$work/${w.top} 2.canvas');
    final dupe = '$work/dupe.canvas';
    File(pathOf(w.top)).renameSync(dupe);
    await w.nb.checkFile(pathOf(w.top));
    await w.nb.checkFile(dupe);
    chosen.writeAsStringSync(text);
    await w.nb.checkFile(chosen.path);
    await w.nb.adoptUnlistedPageFile(chosen.path, w.top);
    // Damaged for a while, and mended with no event.
    chosen.writeAsStringSync('{ damaged');
    await w.nb.checkFile(chosen.path);
    chosen.writeAsStringSync(text);
    looks.clear();
    onAsk = () => silent = true; // it answers the check, and nothing after it
    await w.nb.checkFolders();
    expect(lookedAt(chosen.path), isFalse);
    answer();
    await w.nb.checkFolders();
    expect(lookedAt(chosen.path), isTrue);
  });

  test("a silent drive: the bar says that it isn't responding", () async {
    final drive = _HungDrive(work);
    await IOOverrides.runWithIOOverrides(() async {
      final w = await world();
      await w.nb.open(w.top);
      drive.hangs = true;
      addBox(w.nb);
      final save = w.nb.flush();
      await realIoUntil(() => w.nb.trouble.isTrouble, 'the bar');
      expect(w.nb.trouble.kind, TroubleKind.failing);
      expect(w.nb.trouble.reason, "the drive isn't responding");
      await realIoUntil(
        () => w.nb.trouble.kept == true,
        'the edits to be kept',
      );
      expect(w.nb.trouble.reason, "the drive isn't responding");
      drive.answer();
      await save;
      expect(w.nb.trouble.isTrouble, isFalse);
      expect(onDisk(w.top).nodes, hasLength(1));
    }, drive);
  });

  test("the folder of a page's own file, on a silent drive, is not looked at when another folder is added", () async {
    await countingIo(io, () async {
      final nb = make();
      await nb.load();
      final own = nb.currentId!;
      await nb.addStandaloneFolder(work);
      final id = await nb.createPage(folderPath: work);
      await nb.open(own);
      await nb.flush();
      setGate(nb);
      // Its file is seen gone with its folder, which then comes back.
      await Directory(work).rename('${root.path}/gone');
      await nb.checkFile(pathOf(id));
      await Directory('${root.path}/gone').rename(work);
      silent = true;
      io.blocking.clear();
      final other = await Directory('${root.path}/other').create();
      await nb.addStandaloneFolder(other.path);
      expect(io.blockingIn(other.path), isNotEmpty);
      expect(io.blockingIn(work), isEmpty);
      expect(asked, isNotEmpty);
    });
  });
}
