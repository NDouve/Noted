// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// What the user does to a page, and the replay of kept edits, on a drive that
// doesn't answer (0316, C-4): no call that blocks is made in its folder, and
// nothing is lost or done later unasked. The silent drive is a question that
// doesn't complete; its folder works, so a call that wasn't asked for is counted.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart' show buildModules;
import 'package:noted/src/notebook.dart';
import 'package:noted/src/recovery_store.dart';
import 'package:noted/src/save_trouble.dart';
import 'package:noted_core/noted_core.dart';

import 'support/counting_io.dart';
import 'support/notebook_folder.dart';
import 'support/real_io.dart';
import 'support/same_path.dart';
import 'sync_race_test.dart' show CountingStore;

void main() {
  const limit = Duration(milliseconds: 60);
  late Directory root;
  late String work; // a binder on the drive that falls silent
  late IoLog io;
  late CountingStore store; // of [work]
  late String picked; // for a copy elsewhere
  Completer<void>? hang; // the drive is silent until it completes

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_drive_actions');
    await Directory('${root.path}/pages').create();
    work = (await Directory('${root.path}/drive/Work').create(recursive: true))
        .path;
    picked = '${root.path}/copies';
    hang = null;
    io = IoLog()
      ..hangs = (p) =>
          pathKey(p).startsWith(pathKey(work)) ? hang?.future : null;
  });

  tearDown(() async {
    if (hang case final h? when !h.isCompleted) h.complete();
    for (final nb in notebooksIn(root)) {
      nb.dispose();
    }
    await deleteTestFolder(root);
  });

  void fallSilent() {
    hang = Completer();
    io.blocking.clear();
  }

  void answer() {
    final h = hang!;
    hang = null;
    h.complete();
  }

  String pathOf(String id) => '$work/$id.canvas';
  NotedPage onDisk(String id) => readPage(File(pathOf(id)).readAsStringSync());

  // The page in its file; while it is replaced the file is briefly absent, or held
  // (errno 32 on Windows).
  NotedPage? diskNow(String id) {
    try {
      return onDisk(id);
    } on PathNotFoundException {
      return null;
    } on FileSystemException catch (e) {
      if (e.osError?.errorCode == 32) return null;
      rethrow;
    }
  }

  NotedPage withBox(NotedPage page, double y) => page.insertNode(
    BoxRecord.create(
      id: newId(),
      typeId: 'test.box',
      dataVersion: 1,
      snapshotText: '',
      rev: newId(),
      bounds: Bounds(40, y, 100, 50),
      data: RawJson.encode(const <String, Object?>{}),
    ),
  );

  NotedPage titled(NotedPage page, String title) =>
      page.withMeta(page.meta.withTitle(title));

  // The binder on the drive with a closed page `top`; a page in the default
  // folder is open.
  Future<({Notebook nb, String own, String top, List<String> notices})>
  world({Duration leaveSaveLimit = const Duration(milliseconds: 200)}) async {
    final nb = Notebook(
      PageStore(Directory('${root.path}/pages')),
      buildModules(),
      saveDelay: const Duration(hours: 1),
      leaveSaveLimit: leaveSaveLimit,
      bindersFile: File('${root.path}/app/binders.json'),
      recoveryDirectory: Directory('${root.path}/app/recovery'),
      folderCheckInterval: Duration.zero,
      pickFolder: () async => (await Directory(picked).create()).path,
      storeFactory: (d) =>
          samePath(d.path, work) ? store = CountingStore(d) : PageStore(d),
    );
    nb.driveGateForTest.limit = limit;
    nb.questioner = (q, title) async => true;
    final notices = <String>[];
    nb.attachmentNotices.listen(notices.add);
    await nb.load();
    final own = nb.currentId!;
    await nb.addBinder(work);
    final top = await nb.createPage(binderPath: work);
    await nb.open(own);
    await nb.flush();
    await settleNotebooks(notebooks: [nb]);
    return (nb: nb, own: own, top: top, notices: notices);
  }

  void on(String name, Future<void> Function() body) =>
      test(name, () => countingIo(io, body));

  // Time for a call that isn't to come.
  // no-fixed-wait: nothing says that nothing happens
  Future<void> aWhile() => realIoPause(limit.inMilliseconds * 5);

  void expectNoCall() => expect(io.blockingIn(work), isEmpty);

  group('a closed page, on a silent drive:', () {
    on('a delete is refused, makes no call that blocks, and deletes nothing later', () async {
      final w = await world();
      fallSilent();
      await expectLater(
        w.nb.delete(w.top),
        throwsA(
          isA<NotebookException>().having(
            (e) => e.message,
            'message',
            contains("couldn't be deleted now, so nothing was deleted"),
          ),
        ),
      );
      expectNoCall();
      answer();
      await aWhile();
      expect(File(pathOf(w.top)).existsSync(), isTrue);
      expect(w.nb.binders.single.tree[w.top], isNotNull);
      await w.nb.delete(w.top);
      expect(File(pathOf(w.top)).existsSync(), isFalse);
    });

    on('an Undo makes no call that blocks, keeps the page held, and works once it answers', () async {
      final w = await world();
      final deleted = await w.nb.delete(w.top);
      fallSilent();
      await expectLater(
        w.nb.undoDelete(deleted),
        throwsA(
          isA<PagesNotRestoredException>().having(
            (e) => e.message,
            'message',
            contains("The drive isn't responding."),
          ),
        ),
      );
      expectNoCall();
      answer();
      await realIoUntil(
        () => !w.nb.driveGateForTest.isSilent(work),
        'the answer',
      );
      await w.nb.undoDelete(deleted);
      expect(File(pathOf(w.top)).existsSync(), isTrue);
    });

    on('an Undo of a page and its subpage, whose own folder is silent: both stay held, and each goes back to its own', () async {
      final w = await world();
      // A folder of pages on the drive, as it is silent with [work].
      final loose = (await Directory('${work}Pages').create()).path;
      await w.nb.addStandaloneFolder(loose);
      final sub = await w.nb.createPage(folderPath: loose);
      await w.nb.open(w.own);
      final file = File('$loose/$sub.canvas');
      final page = readPage(file.readAsStringSync());
      file.writeAsStringSync(
        writePage(
          page.withMeta(page.meta.withPlacement(parentId: w.own, order: 0)),
        ),
      );
      await w.nb.checkFile(file.path);
      final deleted = await w.nb.delete(w.own);
      expect(file.existsSync(), isFalse, reason: 'set-up');
      fallSilent();
      await expectLater(
        w.nb.undoDelete(deleted),
        throwsA(
          isA<PagesNotRestoredException>().having(
            (e) => e.message,
            'message',
            contains("The drive isn't responding."),
          ),
        ),
      );
      expect(io.blockingIn(loose), isEmpty);
      final beside = File('${root.path}/pages/$sub.canvas');
      final own = File('${root.path}/pages/${w.own}.canvas');
      expect((beside.existsSync(), own.existsSync()), (false, false));
      answer();
      await realIoUntil(
        () => !w.nb.driveGateForTest.isSilent(loose),
        'the answer',
      );
      await w.nb.undoDelete(deleted);
      expect(
        (file.existsSync(), beside.existsSync(), own.existsSync()),
        (true, false, true),
      );
    });

    for (final (name, change, isMade)
        in <
          (
            String,
            Future<void> Function(Notebook, String),
            bool Function(NotedPage),
          )
        >[
          (
            'a rename',
            (nb, id) => nb.rename(id, 'New'),
            (p) => p.meta.title == 'New',
          ),
          (
            'a background',
            (nb, id) => nb.setBackground(id, PageBackground.dots),
            (p) => p.meta.background == PageBackground.dots,
          ),
          (
            'a layout',
            (nb, id) => nb.setManagedLayout(id, true),
            (p) => p.meta.isManaged,
          ),
        ]) {
      on(
        '$name makes no call that blocks, says that it waits, and is made once it answers',
        () async {
          final w = await world();
          expect(isMade(onDisk(w.top)), isFalse, reason: 'set-up');
          fallSilent();
          var done = false;
          final changed = change(w.nb, w.top).then((_) => done = true);
          await realIoUntil(() => w.notices.isNotEmpty, 'the notice');
          expect(
            w.notices.single,
            contains("still being saved: the drive isn't responding"),
          );
          expect(done, isFalse);
          expectNoCall();
          // Another device changes the page meanwhile: that stays.
          File(pathOf(w.top))
              .writeAsStringSync(writePage(withBox(onDisk(w.top), 0)));
          answer();
          await changed;
          expect(isMade(onDisk(w.top)), isTrue);
          expect(onDisk(w.top).nodes, hasLength(1));
          expect(w.notices, hasLength(1));
        },
      );
    }

    for (final (what, meanwhile)
        in <(String, FutureOr<void> Function(Notebook, String))>[
          ('the page is opened', (nb, id) => unawaited(nb.open(id))),
          ('its binder is removed', (nb, id) => nb.removeBinder(work)),
        ]) {
      on('a delete that waits while $what: nothing is deleted', () async {
        final w = await world();
        w.nb.driveGateForTest.limit = const Duration(seconds: 20);
        fallSilent();
        Object? error;
        final deleted = w.nb
            .delete(w.top)
            .then<void>((_) {}, onError: (Object e) => error = e);
        await aWhile();
        await meanwhile(w.nb, w.top);
        await aWhile();
        expectNoCall();
        answer();
        await deleted;
        expect(error, isA<NotebookException>());
        expect(File(pathOf(w.top)).existsSync(), isTrue);
      });
    }

    on('two renames that wait: the last one stays', () async {
      final w = await world();
      var reads = 0;
      w.nb.syncHook = (point, path) async {
        // The first is slow after its read: the second must not go in between.
        if (point == 'closed-update-read' && ++reads == 1) await aWhile();
      };
      fallSilent();
      final both = [w.nb.rename(w.top, 'First'), w.nb.rename(w.top, 'Second')];
      await aWhile();
      expectNoCall();
      answer();
      await Future.wait(both);
      expect(onDisk(w.top).meta.title, 'Second');
    });

    on('a rename that waits while its binder is removed is not made', () async {
      final w = await world();
      final before = File(pathOf(w.top)).readAsStringSync();
      fallSilent();
      Object? error;
      final renamed = w.nb
          .rename(w.top, 'New')
          .catchError((Object e) => error = e);
      await realIoUntil(() => w.notices.isNotEmpty, 'the notice');
      await w.nb.removeBinder(work);
      answer();
      await renamed;
      expect(error, isA<NotebookException>());
      expect(File(pathOf(w.top)).readAsStringSync(), before);
    });

    on('a move of its page while a rename waits is refused, and the rename is made', () async {
      final w = await world();
      fallSilent();
      final renamed = w.nb.rename(w.top, 'New');
      await realIoUntil(() => w.notices.isNotEmpty, 'the notice');
      await expectLater(
        w.nb.moveToLocation(w.top),
        throwsA(isA<NotebookException>()),
      );
      answer();
      await renamed;
      expect(onDisk(w.top).meta.title, 'New');
      expect(File('${root.path}/pages/${w.top}.canvas').existsSync(), isFalse);
    });

    for (final (how, wait) in [
      ('waits for the drive', false),
      ('has a write that never returns', true),
    ]) {
      on(
        'a second change while the first $how: the user is told of both at once, and neither passes the other',
        () async {
          final w = await world();
          final at = Completer<void>(), hold = Completer<void>();
          if (wait) {
            store.beforeReplaceOnce = () {
              at.complete();
              return hold.future;
            };
          } else {
            fallSilent();
          }
          final first = w.nb.rename(w.top, 'First');
          if (wait) await at.future;
          await realIoUntil(() => w.notices.length == 1, 'the first notice');
          w.nb.driveGateForTest.limit = const Duration(minutes: 1);
          final second = w.nb.rename(w.top, 'Second');
          await realIoUntil(() => w.notices.length == 2, 'the second notice');
          expect(
            w.notices,
            everyElement(
              // The drive answers while only the write hangs.
              wait
                  ? contains("Noted hasn't been able to save the change to")
                  : contains("still being saved: the drive isn't responding"),
            ),
          );
          await aWhile();
          expect(onDisk(w.top).meta.title, isNot(anyOf('First', 'Second')));
          wait ? hold.complete() : answer();
          await Future.wait([first, second]);
          expect(onDisk(w.top).meta.title, 'Second');
          expect(w.notices, hasLength(2));
        },
      );
    }

    for (final leave in [true, false]) {
      on(
        'Noted is closed while changes wait: it asks, naming each, and ${leave ? 'closes' : 'stays, and they are saved'}',
        () async {
          final w = await world();
          await w.nb.rename(w.top, 'Top');
          final asked = <(UserQuestion, String)>[];
          w.nb.questioner = (q, title) async {
            asked.add((q, title));
            return leave;
          };
          fallSilent();
          final changes = [
            w.nb.setBackground(w.top, PageBackground.dots),
            w.nb.setManagedLayout(w.top, true),
            w.nb.rename(w.top, 'Typed'),
          ];
          expect(await w.nb.prepareToExit(), leave);
          expect(asked, [
            (
              UserQuestion.leaveAndLoseSettings,
              'Top (background), Top (layout), Typed',
            ),
          ]);
          expectNoCall();
          answer();
          await Future.wait(changes);
          final meta = onDisk(w.top).meta;
          expect(
            (meta.background, meta.isManaged, meta.title),
            (PageBackground.dots, true, 'Typed'),
          );
          // What was saved is no longer asked about.
          expect(await w.nb.prepareToExit(), isTrue);
          expect(asked, hasLength(1));
        },
      );
    }

    on('Noted is closed and the drive answers meanwhile: the change is saved, and nothing is asked', () async {
      // What exit gives the change to end in: past it the user is asked.
      final w = await world(leaveSaveLimit: const Duration(minutes: 1));
      w.nb.questioner = (q, title) async => fail('asked $q');
      w.nb.driveGateForTest.limit = const Duration(minutes: 1);
      fallSilent();
      final changed = w.nb.rename(w.top, 'Typed');
      Timer(const Duration(milliseconds: 50), answer);
      expect(await w.nb.prepareToExit(), isTrue);
      expect(onDisk(w.top).meta.title, 'Typed');
      await changed;
    });

    test('the notebook is disposed while a change is written: it is saved, and nothing is told', () async {
      final w = await world();
      w.nb.syncHook = (point, path) async {
        if (point == 'closed-update-read') w.nb.dispose();
      };
      await w.nb.rename(w.top, 'Typed');
      expect(onDisk(w.top).meta.title, 'Typed');
    });

    on('a steward inbox is refused: the binder can not be read now', () async {
      final w = await world();
      fallSilent();
      Object? error;
      await w.nb
          .createStewardInbox(work)
          .catchError((Object e) => error = e)
          .timeout(const Duration(seconds: 5));
      expect(
        error,
        isA<NotebookException>().having(
          (e) => e.message,
          'message',
          binderUnreadableNowMessage,
        ),
      );
      expect(onDisk(w.top).nodes, isEmpty);
      answer();
      await aWhile();
      expect(onDisk(w.top).nodes, isEmpty, reason: 'not made later');
    });
  });

  group('the open page, on a silent drive:', () {
    for (final edited in [false, true]) {
      on(
        'a delete ${edited ? 'with an edit ' : ''}is refused, makes no call that blocks, and the page is back',
        () async {
          final w = await world();
          await w.nb.open(w.top);
          if (edited) w.nb.current!.createBoxAt(const Bounds(40, 40, 0, 0));
          fallSilent();
          Object? error;
          await w.nb
              .delete(w.top)
              .then<void>((_) {}, onError: (Object e) => error = e)
              .timeout(const Duration(seconds: 15));
          expect(error, isA<NotebookException>());
          expectNoCall();
          expect(File(pathOf(w.top)).existsSync(), isTrue);
          answer();
          await realIoUntil(() => w.nb.currentId == w.top, 'the page');
          await w.nb.flush();
          expect(onDisk(w.top).nodes, hasLength(edited ? 1 : 0));
        },
      );
    }

    on('a title, a background and a layout are on screen at once, with no call that blocks, and saved once it answers', () async {
      final w = await world();
      await w.nb.open(w.top);
      fallSilent();
      await w.nb.rename(w.top, 'New');
      await w.nb.setBackground(w.top, PageBackground.dots);
      await w.nb.setManagedLayout(w.top, true);
      final saved = w.nb.flush();
      await aWhile();
      expectNoCall();
      answer();
      await saved;
      final meta = onDisk(w.top).meta;
      expect(
        (meta.title, meta.background, meta.isManaged),
        ('New', PageBackground.dots, true),
      );
    });
  });

  on('an Undo beside another file, silent once its copy is out: no call that blocks, and the copy is merged once it answers', () async {
    final w = await world();
    final theirs = withBox(titled(onDisk(w.top), 'Theirs'), 0);
    final deleted = await w.nb.delete(w.top);
    File(pathOf(w.top)).writeAsStringSync(writePage(theirs));
    File? copy;
    io.hangs = (p) {
      if (!pathKey(p).startsWith(pathKey(work))) return null;
      if (copy == null) {
        for (final f in Directory(work).listSync().whereType<File>()) {
          if (f.path.endsWith('.canvas') && !samePath(f.path, pathOf(w.top))) {
            copy = f;
            fallSilent();
          }
        }
      }
      return hang?.future;
    };
    await expectLater(
      w.nb.undoDelete(deleted),
      throwsA(
        isA<NotebookException>().having(
          (e) => e.message,
          'message',
          contains('kept beside it as a copy'),
        ),
      ),
    );
    expectNoCall();
    expect(copy!.existsSync(), isTrue);
    answer();
    await realIoUntil(() => !copy!.existsSync(), 'the copy to be merged');
    expect(onDisk(w.top).nodes, hasLength(1));
  });

  group('Save a copy elsewhere, on a silent drive:', () {
    on('the page is copied from the screen with no call that blocks', () async {
      final w = await world();
      await w.nb.open(w.top);
      w.nb.current!.createBoxAt(const Bounds(40, 40, 0, 0));
      fallSilent();
      await w.nb.saveCopyElsewhere().timeout(const Duration(seconds: 5));
      expectNoCall();
      final copy = Directory('${root.path}/copies')
          .listSync()
          .whereType<File>()
          .singleWhere((f) => f.path.endsWith('.canvas'));
      expect(readPage(copy.readAsStringSync()).nodes, hasLength(1));
    });

    on('a copy to a folder on it is refused', () async {
      final w = await world();
      picked = work;
      fallSilent();
      await expectLater(
        w.nb.saveCopyElsewhere().timeout(const Duration(seconds: 5)),
        throwsA(
          isA<NotebookException>().having(
            (e) => e.message,
            'message',
            contains("the drive isn't responding"),
          ),
        ),
      );
      expectNoCall();
    });
  });

  on('Noted closes while a save waits: no call that blocks, and the edits stay kept', () async {
    final w = await world();
    await w.nb.open(w.top);
    w.nb.current!.createBoxAt(const Bounds(40, 40, 0, 0));
    final before = File(pathOf(w.top)).readAsStringSync();
    fallSilent();
    unawaited(w.nb.flush().catchError((Object _) {}));
    await realIoUntil(() => w.nb.trouble.kept == true, 'the edits kept');
    w.nb.dispose();
    await aWhile();
    expectNoCall();
    expect(File(pathOf(w.top)).readAsStringSync(), before);
    expect(
      Directory('${root.path}/app/recovery')
          .listSync()
          .where((f) => f.path.endsWith('.entry')),
      isNotEmpty,
    );
  });

  on('Noted closes while an open waits: no call that blocks', () async {
    final w = await world();
    fallSilent();
    unawaited(w.nb.open(w.top).catchError((Object _) {}));
    await aWhile();
    w.nb.dispose();
    await aWhile();
    expectNoCall();
  });

  on('a save that never returns, whose page was left: the folder checks go on once the drive answers', () async {
    final w = await world();
    await w.nb.open(w.top);
    final at = Completer<void>(), hold = Completer<void>();
    store.beforeReplaceOnce = () {
      at.complete();
      return hold.future;
    };
    w.nb.current!.createBoxAt(const Bounds(40, 40, 0, 0));
    unawaited(w.nb.flush().catchError((Object _) {}));
    await at.future;
    await realIoUntil(
      () => w.nb.driveGateForTest.isSilent(work),
      'the save to be late',
    );
    await w.nb.open(w.own);
    await realIoUntil(
      () => !w.nb.driveGateForTest.isSilent(work),
      'the folder to count again',
    );
    io.clear();
    unawaited(w.nb.folderTickForTest());
    await realIoUntil(
      () => io.existsChecks('${root.path}/pages') > 0,
      'the folder check',
    );
    hold.complete();
  });

  group('the replay of kept edits, on a silent drive:', () {
    // Edits to the closed page `top`, kept in recovery, with one more box.
    Future<RecoveryEntry> keep(
      Notebook nb,
      NotedPage page,
      NotedPage base, {
      int minute = 0,
    }) => nb.recoveryStoreForTest!.write(
      folder: work,
      page: page,
      baseText: writePage(base),
      time: DateTime.utc(2026, 1, 1, 0, minute),
      freshSlot: true,
    );

    List<RecoveryEntry> kept(Notebook nb) =>
        nb.recoveryStoreForTest!.indexEntries.toList();

    // A pass that waits for the drive.
    Future<void> replay(Notebook nb) async {
      fallSilent();
      unawaited(nb.recoverNowForTest());
      await aWhile();
    }

    on(
      'no call that blocks, the edits stay kept, and land once it answers',
      () async {
        final w = await world();
        final base = onDisk(w.top);
        await keep(w.nb, withBox(base, 0), base);
        await replay(w.nb);
        expectNoCall();
        expect(kept(w.nb), hasLength(1));
        expect(w.nb.isBusy(w.top), isFalse, reason: 'free to open');
        answer();
        await realIoUntil(() => kept(w.nb).isEmpty, 'the edits to land');
        expect(onDisk(w.top).nodes, hasLength(1));
      },
    );

    on('it answers after the pass went on: they land by themselves', () async {
      final w = await world();
      final base = onDisk(w.top);
      await keep(w.nb, withBox(base, 0), base);
      fallSilent();
      await w.nb.recoverNowForTest();
      expectNoCall();
      expect(kept(w.nb), hasLength(1));
      answer();
      await realIoUntil(() => kept(w.nb).isEmpty, 'the edits to land');
      expect(onDisk(w.top).nodes, hasLength(1));
    });

    on('files kept for a page: no call that blocks, and they land at the next folder check', () async {
      final w = await world();
      final folder = assetsFolderName(w.top);
      final bytes = [1, 2, 3];
      final name = attachmentFileName(
        ContentIdentity.ofBytes(bytes).sha256,
        'txt',
      );
      final from = await Directory('${root.path}/app/recovery/$folder')
          .create(recursive: true);
      await File('${from.path}/$name').writeAsBytes(bytes);
      fallSilent();
      await w.nb.recoverNowForTest();
      expectNoCall();
      expect(File('${from.path}/$name').existsSync(), isTrue);
      answer();
      await w.nb.folderTickForTest();
      await realIoUntil(() => !from.existsSync(), 'the files to land');
      expect(File('$work/$folder/$name').readAsBytesSync(), bytes);
    });

    on('newer edits are kept meanwhile: both land, once', () async {
      final w = await world();
      final base = onDisk(w.top);
      final first = withBox(base, 0);
      final read = await keep(w.nb, first, base);
      await replay(w.nb);
      await w.nb.keepClosedForTest(withBox(first, 100), base, work);
      expect(
        kept(w.nb).any((e) => e.gen == read.gen),
        isFalse,
        reason: 'set-up: the entry the pass read is gone',
      );
      expectNoCall();
      answer();
      await realIoUntil(() => kept(w.nb).isEmpty, 'the edits to land');
      expect(onDisk(w.top).nodes, hasLength(2));
    });

    on('the page is opened meanwhile: they land once', () async {
      final w = await world();
      final base = onDisk(w.top);
      await keep(w.nb, withBox(base, 0), base);
      await replay(w.nb);
      unawaited(w.nb.open(w.top));
      await aWhile();
      expectNoCall();
      answer();
      await realIoUntil(() => w.nb.current != null, 'the page');
      await realIoUntil(() => kept(w.nb).isEmpty, 'the edits to land');
      await realIoUntil(
        () => w.nb.currentId == w.top && !w.nb.current!.readOnly,
        'the page to be editable',
      );
      expect(w.nb.current!.page.nodes, hasLength(1));
      expect(onDisk(w.top).nodes, hasLength(1));
    });

    on('they are discarded meanwhile: they do not land', () async {
      final w = await world();
      final base = onDisk(w.top);
      final before = File(pathOf(w.top)).readAsStringSync();
      final e = await keep(w.nb, withBox(base, 0), base);
      await replay(w.nb);
      await w.nb.recoveryStoreForTest!.delete(e, byUser: true);
      answer();
      await aWhile();
      expect(File(pathOf(w.top)).readAsStringSync(), before);
    });

    on(
      'the page is busy when it answers: they wait until it is free',
      () async {
        final w = await world();
        final base = onDisk(w.top);
        final before = File(pathOf(w.top)).readAsStringSync();
        await keep(w.nb, withBox(base, 0), base);
        await replay(w.nb);
        w.nb.setBusyForTest(w.top, true);
        answer();
        await aWhile();
        expect(w.nb.isBusy(w.top), isTrue);
        expect(File(pathOf(w.top)).readAsStringSync(), before);
        expect(kept(w.nb), hasLength(1));
        w.nb.setBusyForTest(w.top, false);
        await realIoUntil(() => kept(w.nb).isEmpty, 'the edits to land');
        expect(onDisk(w.top).nodes, hasLength(1));
      },
    );

    on('the binder is removed meanwhile: they stay kept', () async {
      final w = await world();
      final base = onDisk(w.top);
      final before = File(pathOf(w.top)).readAsStringSync();
      await keep(w.nb, withBox(base, 0), base);
      await replay(w.nb);
      await w.nb.removeBinder(work);
      answer();
      await aWhile();
      expect(File(pathOf(w.top)).readAsStringSync(), before);
      expect(kept(w.nb), hasLength(1));
    });

    on('a move of the page meanwhile is refused; they land, and go with it when it is moved', () async {
      final w = await world();
      final base = onDisk(w.top);
      await keep(w.nb, withBox(base, 0), base);
      await replay(w.nb);
      await expectLater(
        w.nb.moveToLocation(w.top),
        throwsA(isA<NotebookException>()),
      );
      answer();
      await realIoUntil(() => kept(w.nb).isEmpty, 'the edits to land');
      await w.nb.moveToLocation(w.top);
      final there = File('${root.path}/pages/${w.top}.canvas');
      expect(readPage(there.readAsStringSync()).nodes, hasLength(1));
      expect(File(pathOf(w.top)).existsSync(), isFalse);
    });

    on('two entries of one page land in their order', () async {
      final w = await world();
      final base = onDisk(w.top);
      final one = titled(withBox(base, 0), 'One');
      final two = titled(withBox(one, 100), 'Two');
      await keep(w.nb, one, base);
      await keep(w.nb, two, one, minute: 1);
      final titles = <String>{};
      await replay(w.nb);
      expectNoCall();
      expect(kept(w.nb), hasLength(2));
      final watch = Timer.periodic(const Duration(milliseconds: 1), (_) {
        if (diskNow(w.top)?.meta.title case final t?) titles.add(t);
      });
      answer();
      await realIoUntil(() => kept(w.nb).isEmpty, 'the edits to land');
      watch.cancel();
      expect(onDisk(w.top).meta.title, 'Two');
      expect(onDisk(w.top).nodes, hasLength(2));
      expect(
        titles.toList().indexOf('Two'),
        greaterThanOrEqualTo(titles.toList().indexOf('One')),
      );
    });
  });
}
