// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A drive that doesn't answer never blocks the window (0316, C-4): the folder
// timer, the checks and the watcher ask first. The silent drive is a question
// that doesn't complete; its folder works, so any call that blocks is counted
// (support/counting_io.dart) instead of hanging the test.

import 'dart:async';
import 'dart:convert' show utf8;
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart' show buildModules;
import 'package:noted/src/binder_names.dart' show KeepsName;
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';

import 'support/counting_io.dart';
import 'support/icloud_world.dart';
import 'support/notebook_folder.dart';
import 'support/real_io.dart';
import 'support/same_path.dart';

void main() {
  late Directory root;
  late String pages;
  late String drive; // the drive that falls silent
  late String work; // a binder on it
  late IoLog io;
  late List<String> asked;
  late Map<String, Completer<Object?>> open; // by pathKey
  late List<String> looks; // the page files looked at
  bool Function(String folder) silent = (_) => false;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_drive');
    pages = (await Directory('${root.path}/pages').create()).path;
    drive = (await Directory('${root.path}/drive').create()).path;
    work = (await Directory('$drive/Work').create()).path;
    io = IoLog();
    asked = [];
    open = {};
    looks = [];
    silent = (_) => false;
  });

  tearDown(() async {
    for (final nb in notebooksIn(root)) {
      nb.dispose();
    }
    await deleteTestFolder(root);
  });

  // What a question about [folder] is answered with now; not counted.
  FileSystemEntityType typeNow(String folder) =>
      Zone.root.run(() => FileSystemEntity.typeSync(folder));

  void answer(String folder) {
    silent = (_) => false;
    open.remove(pathKey(folder))!.complete(typeNow(folder));
  }

  void setGate(Notebook nb) {
    nb.driveGateForTest.question = (f) {
      asked.add(f);
      return silent(f)
          ? (open[pathKey(f)] = Completer<Object?>()).future
          : Future.value(typeNow(f));
    };
    nb.driveGateForTest.limit = const Duration(milliseconds: 60);
    nb.syncHook = (point, path) async {
      if (point == 'check-start') looks.add(path.split(RegExp(r'[/\\]')).last);
    };
  }

  Notebook make({bool watch = false, Duration interval = Duration.zero}) {
    final nb = Notebook(
      PageStore(Directory(pages)),
      buildModules(),
      saveDelay: const Duration(hours: 1),
      bindersFile: File('${root.path}/app/binders.json'),
      recoveryDirectory: Directory('${root.path}/app/recovery'),
      watchFiles: watch,
      watchDebounce: const Duration(milliseconds: 10),
      folderCheckInterval: interval,
    );
    setGate(nb);
    return nb;
  }

  // A notebook with a page of its own (open) and the binder with page `p1`,
  // both saved and idle, and nothing counted yet.
  Future<({Notebook nb, BinderSection s, String own, String p1})> world({
    bool watch = false,
    Duration interval = Duration.zero,
  }) async {
    final nb = make(watch: watch, interval: interval);
    await nb.load();
    final own = nb.currentId!;
    final s = await nb.addBinder(work);
    final p1 = await nb.createPage(binderPath: s.path);
    await nb.open(own);
    await nb.flush();
    await settleNotebooks(notebooks: [nb]);
    io.blocking.clear();
    io.clear();
    asked.clear();
    looks.clear();
    return (nb: nb, s: s, own: own, p1: p1);
  }

  void driveSilent() => silent = (f) => samePath(f, work);

  // Someone else gives page [id] of the binder another title.
  Future<void> retitle(String id, String title) async {
    final f = File('$work/$id.canvas');
    final page = readPage(await f.readAsString());
    await f.writeAsString(
      writePage(page.withMeta(page.meta.withTitle(title))),
      flush: true,
    );
  }

  PageMeta? metaOf(Notebook nb, String id) =>
      nb.tree[id] ?? nb.binders.map((b) => b.tree[id]).nonNulls.firstOrNull;
  String? titleOf(Notebook nb, String id) => metaOf(nb, id)?.title;

  // How often a folder check looked at the default folder, and how often one does.
  int checks() => io.existsChecks(pages);
  Future<int> checksOfOne(Notebook nb) async {
    await nb.folderTickForTest();
    await nb
        .inboxTickForTest(); // the tick's own inbox look is not awaited by it
    final n = checks();
    expect(n, greaterThan(0));
    io.clear();
    io.blocking.clear();
    asked.clear();
    looks.clear();
    return n;
  }

  Future<void> idle(Notebook nb) => settleNotebooks(notebooks: [nb]);

  test('ten ticks on a silent drive: no call that blocks, one question; its answer runs one tick', () async {
    await countingIo(io, () async {
      final w = await world();
      final one = await checksOfOne(w.nb);
      await retitle(w.p1, 'Changed elsewhere');
      driveSilent();
      io.blocking.clear();
      for (var i = 0; i < 10; i++) {
        await w.nb.folderTickForTest();
      }
      await idle(w.nb);
      expect(io.blockingIn(drive), isEmpty);
      expect(asked.where((f) => samePath(f, work)), hasLength(1));
      expect(checks(), 0, reason: 'the whole tick is put off');
      expect(w.s.missing, isFalse, reason: 'silent is not missing');
      expect(w.nb.binders.single.path, isPath(work));
      expect(metaOf(w.nb, w.p1), isNotNull);

      answer(work);
      await realIoUntil(() => checks() > 0, 'the tick that was put off');
      await idle(w.nb);
      expect(checks(), one);
    });
  });

  test('checkFolders on a silent drive completes, blocks nothing, and runs once on its answer', () async {
    await countingIo(io, () async {
      final w = await world();
      final one = await checksOfOne(w.nb);
      driveSilent();
      await Future.wait([for (var i = 0; i < 4; i++) w.nb.checkFolders()]);
      expect(w.nb.checkQueueIdleForTest, isTrue, reason: 'put off, not queued');
      expect(io.blockingIn(drive), isEmpty);
      expect(checks(), 0);
      answer(work);
      await realIoUntil(() => checks() > 0, 'the check that was put off');
      await idle(w.nb);
      expect(checks(), one);
    });
  });

  test('a watcher event, checkFile and filesChanged on a silent drive: kept once, taken in on its answer', () async {
    await countingIo(io, () async {
      final w = await world();
      await retitle(w.p1, 'Changed elsewhere');
      driveSilent();
      io.blocking.clear();
      final path = '$work/${w.p1}.canvas';
      await w.nb.watcherLookForTest(path);
      expect(io.blockingIn(drive), isEmpty, reason: 'the watcher');
      await w.nb.checkFile(path);
      expect(io.blockingIn(drive), isEmpty, reason: 'checkFile');
      await w.nb.filesChanged([path, path]);
      expect(io.blockingIn(drive), isEmpty, reason: 'filesChanged');
      expect(looks, isEmpty);
      expect(asked.where((f) => samePath(f, work)), hasLength(1));
      expect(titleOf(w.nb, w.p1), isNot('Changed elsewhere'));

      answer(work);
      await realIoUntil(
        () => titleOf(w.nb, w.p1) == 'Changed elsewhere',
        'the change to be taken in',
      );
      await idle(w.nb);
      expect(looks, ['${w.p1}.canvas']);
    });
  });

  final firstToAsk = <String, Future<void> Function(Notebook nb, String path)>{
    'checkFile': (nb, path) => nb.checkFile(path),
    'the watcher': (nb, path) => nb.watcherLookForTest(path),
    'filesChanged': (nb, path) => nb.filesChanged([path]),
  };
  for (final MapEntry(key: name, value: look) in firstToAsk.entries) {
    test(
      '$name is the first to meet the silent drive: nothing blocks, and the change is taken in later',
      () async {
        await countingIo(io, () async {
          final w = await world();
          await retitle(w.p1, 'Changed elsewhere');
          driveSilent();
          io.blocking.clear();
          await look(w.nb, '$work/${w.p1}.canvas');
          expect(io.blockingIn(drive), isEmpty);
          expect(looks, isEmpty);
          answer(work);
          await realIoUntil(
            () => titleOf(w.nb, w.p1) == 'Changed elsewhere',
            'the change to be taken in',
          );
        });
      },
    );
  }

  test(
    'a binder file and its copies on a silent drive wait for its answer',
    () async {
      await countingIo(io, () async {
        final w = await world();
        final file = File('$work/$binderFileName');
        await file.writeAsString(
          (await file.readAsString()).replaceFirst('"Work"', '"Renamed"'),
          flush: true,
        );
        driveSilent();
        io.blocking.clear();
        await w.nb.checkBinderFile(file.path);
        expect(io.blockingIn(drive), isEmpty, reason: 'the binder file');
        await w.nb.refreshBinderCopies(work);
        expect(io.blockingIn(drive), isEmpty, reason: 'its copies');
        await w.nb.filesChanged([file.path, '$work/noted-binder-PC.json']);
        expect(io.blockingIn(drive), isEmpty, reason: 'filesChanged');
        expect(w.nb.binders.single.title, 'Work');
        answer(work);
        await realIoUntil(
          () => w.nb.binders.single.title == 'Renamed',
          'the binder file to be read',
        );
      });
    },
  );

  test('real watcher events on a silent drive: nothing blocks, and the page is listed on its answer', () async {
    await countingIo(io, () async {
      final w = await world(watch: true);
      driveSilent();
      final text = writePage(
        NotedPage.create(
          PageMeta.create(id: 'ext1', title: 'From elsewhere', order: 7),
        ),
      );
      await File('$work/ext1.canvas').writeAsString(text, flush: true);
      await File('$work/noted-binder-PC.json').writeAsString('{}', flush: true);
      await realIoUntil(
        () => w.nb.driveGateForTest.isSilent(work),
        'the event to ask the drive',
      );
      await idle(w.nb);
      expect(io.blockingIn(drive), isEmpty);
      expect(metaOf(w.nb, 'ext1'), isNull);
      answer(work);
      await realIoUntil(
        () => metaOf(w.nb, 'ext1') != null,
        'the page to be listed',
      );
    });
  });

  test('a call that blocks names its caller; only the one the Windows watcher makes itself is left out', () async {
    await countingIo(io, () async {
      File('$work/a').existsSync();
      FileSystemEntity.typeSync('$drive\\Work\\b');
      FileSystemEntity.typeSync('${work}2');
      expect(io.blockingIn(work), hasLength(2), reason: 'either separator');
      expect('${io.blockingIn(work)}', contains('drive_gate_notebook_test'));
    });
    StackTrace stack(String caller) => StackTrace.fromString(
      '#0      _CountingOverrides.fseGetTypeSync (file:///t/support/counting_io.dart:108:14)\n'
      '#1      FileSystemEntity._getTypeSync (dart:io/file_system_entity.dart:852:22)\n'
      '#2      $caller\n'
      '#3      _WatchedPath.addEvent (dart:io-patch/file_patch.dart:252:34)\n',
    );
    expect(
      isWatcherOfDartIo(
        stack(
          '_NativeFSEvent.isDirectory (dart:io-patch/file_patch.dart:695:31)',
        ),
      ),
      isTrue,
    );
    expect(
      isWatcherOfDartIo(
        stack(
          'Notebook._onFileEvent (package:noted/src/notebook.dart:21865:5)',
        ),
      ),
      isFalse,
      reason: 'a call of the app in the same event',
    );
  });

  test('a save in another folder lands while the drive is silent', () async {
    await countingIo(io, () async {
      final w = await world();
      driveSilent();
      final tick = w.nb.folderTickForTest();
      w.nb.current!.createBoxAt(const Bounds(40, 40, 0, 0));
      await w.nb.flush();
      final saved = readPage(
        await File('$pages/${w.own}.canvas').readAsString(),
      );
      expect(saved.nodes, hasLength(1));
      await tick;
      w.nb.current!.createBoxAt(const Bounds(40, 400, 0, 0));
      await w.nb.flush();
      expect(
        readPage(await File('$pages/${w.own}.canvas').readAsString()).nodes,
        hasLength(2),
      );
      expect(io.blockingIn(drive), isEmpty);
    });
  });

  test(
    'disposed while it waits: every wait ends, and a late answer does nothing',
    () async {
      await countingIo(io, () async {
        final w = await world();
        w.nb.driveGateForTest.limit = const Duration(
          hours: 1,
        ); // only dispose can end these
        driveSilent();
        final waits = [
          w.nb.checkFolders(),
          w.nb.folderTickForTest(),
          w.nb.checkFile('$work/${w.p1}.canvas'),
          w.nb.filesChanged(['$work/${w.p1}.canvas']),
          w.nb.discoverBinders(),
          w.nb.inboxTickForTest(),
        ];
        final late = open;
        w.nb.dispose();
        await Future.wait(waits).timeout(const Duration(seconds: 10));
        late[pathKey(work)]!.complete(null);
        await idle(w.nb);
        expect(looks, isEmpty);
        expect(checks(), 0);
        expect(io.blockingIn(drive), isEmpty);
      });
    },
  );

  test('a binder removed while its drive is silent: the tick that was put off runs', () async {
    await countingIo(io, () async {
      final w = await world();
      driveSilent();
      await w.nb.folderTickForTest();
      expect(checks(), 0);
      await w.nb.removeBinder(work);
      await realIoUntil(() => checks() > 0, 'the tick that was put off');
      expect(open, contains(pathKey(work)), reason: 'it never answered');
    });
  });

  test('discovery waits for a silent folder it looks in', () async {
    await countingIo(io, () async {
      final w = await world();
      await Directory('$drive/New').create();
      await File('$work/$binderFileName').copy('$drive/New/$binderFileName');
      final f = File('$drive/New/$binderFileName');
      final id = BinderStore(Directory(work));
      final own = (await id.read() as BinderFound).binder.id;
      await f.writeAsString(
        (await f.readAsString()).replaceAll(own, 'ffff000000000001'),
        flush: true,
      );
      silent = (f) => samePath(f, drive);
      io.blocking.clear();
      await w.nb.discoverBinders();
      expect(w.nb.binders, hasLength(1));
      expect(io.blockingIn(drive), isEmpty);
      answer(drive);
      await realIoUntil(
        () => w.nb.binders.length == 2,
        'the binder to be found',
      );
    });
  });

  test(
    'the inbox tick and refreshInboxes leave a silent drive alone',
    () async {
      await countingIo(io, () async {
        final w = await world();
        await w.nb.inboxTickForTest();
        expect(
          io.blockingIn(work),
          isNotEmpty,
          reason: 'they do block on a drive that answers',
        );
        driveSilent();
        io.blocking.clear();
        await w.nb.inboxTickForTest();
        expect(io.blockingIn(drive), isEmpty, reason: 'the tick');
        await w.nb.refreshInboxes();
        expect(io.blockingIn(drive), isEmpty, reason: 'after a sync round');
      });
    },
  );

  test(
    "an event about attachments leaves the open page's silent drive alone",
    () async {
      await countingIo(io, () async {
        final w = await world(watch: true);
        await w.nb.open(w.p1);
        await idle(w.nb);
        var told = 0;
        w.nb.attachments!.addListener(() => told++);
        driveSilent();
        io.blocking.clear();
        await w.nb.filesChanged(['$work/${w.p1}.assets/a.png']);
        expect(io.blockingIn(drive), isEmpty);
        expect(told, 0);
        answer(work);
        await realIoUntil(() => told > 0, 'the attachments to be told');
      });
    },
  );

  test(
    'the watchers are matched to the folders without a call on a silent one',
    () async {
      await countingIo(io, () async {
        final w = await world(watch: true);
        // A binder that can't be used is watched while its folder exists.
        await File('$work/$binderFileName')
            .writeAsString('{ damaged', flush: true);
        await w.nb.checkBinderFile('$work/$binderFileName');
        expect(w.s.available, isFalse);
        await idle(w.nb);
        silent = (f) => samePath(f, work) || samePath(f, drive);
        await w.nb.discoverBinders(); // asks both
        io.blocking.clear();
        final other = await Directory('${root.path}/other').create();
        await w.nb.addStandaloneFolder(
          other.path,
        ); // matches the watchers again
        expect(io.blockingIn(other.path), isNotEmpty);
        expect(io.blockingIn(drive), isEmpty);
      });
    },
  );

  test(
    'a folder that can be used but is silent is watched once it answers',
    () async {
      await countingIo(io, () async {
        final w = await world(watch: true);
        final notes = await Directory('$drive/Notes').create();
        silent = (f) => samePath(f, notes.path);
        expect(await w.nb.driveGateForTest.answers(notes.path), isFalse);
        await w.nb.addStandaloneFolder(notes.path);
        await idle(w.nb);
        expect(io.watched, isNot(contains(isPath(notes.path))));
        answer(notes.path);
        await realIoUntil(
          () => io.watched.any(isAt(notes.path)),
          'the folder to be watched',
        );
      });
    },
  );

  test('a folder nobody has asked is watched only after it answers', () async {
    await countingIo(io, () async {
      final w = await world(watch: true);
      final away = await Directory('${root.path}/away/Second')
          .create(recursive: true);
      final parent = away.parent.path;
      silent = (f) => samePath(f, parent);
      await w.nb.addBinder(away.path);
      await idle(w.nb);
      expect(io.blocking.where((c) => samePath(c.path, parent)), isEmpty);
      answer(parent);
      await realIoUntil(
        () => io.blocking.any((c) => samePath(c.path, parent)),
        'the parent to be watched',
      );
    });
  });

  test(
    'a drive that falls silent while a check is queued: put off at its turn',
    () async {
      await countingIo(io, () async {
        final w = await world();
        final path = '$work/${w.p1}.canvas';
        final hold = Completer<void>();
        final saving = w.nb.runOnChainForTest(() => hold.future);
        final waits = [
          w.nb.checkFile(path),
          w.nb.checkFolders(),
        ]; // asked, answered, queued
        await pumpEventQueue();
        driveSilent();
        expect(await w.nb.driveGateForTest.answers(work), isFalse);
        io.blocking.clear();
        hold.complete();
        await saving;
        await Future.wait(waits);
        expect(io.blockingIn(drive), isEmpty);
        expect(looks, isEmpty);
        expect(checks(), 0);
        answer(work);
        await realIoUntil(
          () => looks.isNotEmpty && checks() > 0,
          'both to run',
        );
      });
    },
  );

  // The questions about the folders in [slow] take so many ms, over the limit of
  // 60 ms; they are always answered.
  void slowDrives(Notebook nb, Map<String, int> slow) {
    final times = {for (final MapEntry(:key, :value) in slow.entries) pathKey(key): value};
    nb.driveGateForTest.question = (f) {
      asked.add(f);
      final ms = times[pathKey(f)];
      return ms == null
          ? Future.value(typeNow(f))
          : Future.delayed(Duration(milliseconds: ms), () => typeNow(f));
    };
  }

  test('a drive that always answers, but late: the tick runs', () async {
    await countingIo(io, () async {
      final w = await world();
      final one = await checksOfOne(w.nb);
      slowDrives(w.nb, {work: 100});
      await w.nb.folderTickForTest();
      expect(checks(), 0);
      await realIoUntil(() => checks() > 0, 'the tick on the slow drive');
      await idle(w.nb);
      expect(checks(), one);
    });
  });

  test(
    'a drive that always answers, but late: checkFile takes the change in',
    () async {
      await countingIo(io, () async {
        final w = await world();
        await retitle(w.p1, 'Changed elsewhere');
        slowDrives(w.nb, {work: 100});
        await w.nb.checkFile('$work/${w.p1}.canvas');
        await realIoUntil(
          () => titleOf(w.nb, w.p1) == 'Changed elsewhere',
          'the change to be taken in',
        );
        await idle(w.nb);
        expect(looks, ['${w.p1}.canvas']);
      });
    },
  );

  test(
    'a folder that is gone, on a drive that says so late: shown as missing',
    () async {
      await countingIo(io, () async {
        final w = await world();
        slowDrives(w.nb, {work: 100});
        await Directory(work).rename('${root.path}/gone');
        await w.nb.folderTickForTest();
        expect(w.s.missing, isFalse);
        await realIoUntil(
          () => w.nb.binders.single.missing,
          'the binder to be missing',
        );
      });
    },
  );

  for (final speeds in [
    [100, 250],
    [250, 100],
    [100, 240, 250],
    [250, 100, 240],
  ]) {
    test(
      'slow folders ($speeds ms): one folder check, after few questions',
      () async {
        await countingIo(io, () async {
          final w = await world();
          final folders = [work];
          for (var i = 1; i < speeds.length; i++) {
            final f = await Directory('${root.path}/slow$i/Notes')
                .create(recursive: true);
            await w.nb.addStandaloneFolder(f.path);
            folders.add(f.path);
          }
          final one = await checksOfOne(w.nb);
          slowDrives(w.nb, Map.fromIterables(folders, speeds));
          await w.nb.checkFolders();
          await realIoUntil(
            () => checks() > 0,
            'the check of the slow folders',
          );
          await idle(w.nb);
          expect(checks(), one);
          for (final f in folders) {
            expect(
              asked.where((a) => samePath(a, f)).length,
              lessThanOrEqualTo(3),
              reason: '$f: once, and again only on a machine that stalls',
            );
          }
        });
      },
    );
  }

  test('three folders that always answer late, two thirds of a cycle apart: the ticks keep looking', () async {
    await countingIo(io, () async {
      final w = await world();
      final folders = [work];
      for (var i = 1; i < 3; i++) {
        final f = await Directory('${root.path}/slow$i/Notes')
            .create(recursive: true);
        await w.nb.addStandaloneFolder(f.path);
        folders.add(f.path);
      }
      await checksOfOne(w.nb);
      const cycle = 600;
      slowDrives(w.nb, {for (final f in folders) f: cycle});
      for (final f in folders) {
        unawaited(
          w.nb.driveGateForTest.answers(f),
        ); // as a look at one file does
        // no-fixed-wait: the offset between the questions
        await Future<void>.delayed(
          const Duration(milliseconds: 2 * cycle ~/ 3),
        );
      }
      var runs = 0, before = 0;
      var longest = Duration.zero;
      final gap = Stopwatch()..start();
      while (runs < 6 && gap.elapsed < const Duration(seconds: 10)) {
        unawaited(w.nb.folderTickForTest());
        // no-fixed-wait: the time between two ticks
        await Future<void>.delayed(const Duration(milliseconds: 100));
        if (checks() == before) continue;
        before = checks();
        runs++;
        if (gap.elapsed > longest) longest = gap.elapsed;
        gap.reset();
      }
      expect(runs, 6, reason: 'folder checks');
      expect(longest, lessThan(const Duration(milliseconds: 8 * cycle)));
      for (final f in folders) {
        expect(asked.where((a) => samePath(a, f)).length, lessThan(30), reason: f);
      }
      setGate(w.nb);
      await realIoUntil(() => w.nb.checkQueueIdleForTest, 'the last look');
    });
  });

  test('a folder that never answers: the watcher and the saves of the others go on, and the ticks when it is removed', () async {
    await countingIo(io, () async {
      final w = await world(watch: true);
      driveSilent();
      for (var i = 0; i < 3; i++) {
        await w.nb.folderTickForTest();
      }
      final text = writePage(
        NotedPage.create(
          PageMeta.create(id: 'ext1', title: 'From elsewhere', order: 7),
        ),
      );
      await File('$pages/ext1.canvas').writeAsString(text, flush: true);
      await realIoUntil(
        () => metaOf(w.nb, 'ext1') != null,
        "the other folder's watcher",
      );
      w.nb.current!.createBoxAt(const Bounds(40, 40, 0, 0));
      await w.nb.flush();
      expect(
        readPage(await File('$pages/${w.own}.canvas').readAsString()).nodes,
        hasLength(1),
      );
      io.clear();
      await w.nb.folderTickForTest();
      expect(checks(), 0);
      expect(io.blockingIn(drive), isEmpty);
      await w.nb.removeBinder(work);
      await realIoUntil(() => checks() > 0, 'the tick that was put off');
      expect(open, contains(pathKey(work)), reason: 'it never answered');
    });
  });

  test('an inbox on a drive that always answers late is read', () async {
    await countingIo(io, () async {
      final w = await world();
      slowDrives(w.nb, {work: 100});
      io.blocking.clear();
      await w.nb.inboxTickForTest();
      expect(io.blockingIn(work), isEmpty);
      await realIoUntil(() => io.blockingIn(work).isNotEmpty, 'the inbox');
    });
  });

  // A look that was put off runs, and the file changes once more after it was
  // read: that event is a look of its own.
  void onceAfterRead(String path, void Function() then) {
    final outside = Zone.current;
    io.afterRead = (p) {
      if (!samePath(p, path)) return;
      io.afterRead = null;
      outside.run(then); // not part of the check that reads
    };
  }

  for (final MapEntry(key: name, value: look) in {
    'the watcher': firstToAsk['the watcher']!,
    'filesChanged': firstToAsk['filesChanged']!,
  }.entries) {
    test(
      '$name: a page that changes while its put-off look runs is looked at again',
      () async {
        await countingIo(io, () async {
          final w = await world();
          final path = '$work/${w.p1}.canvas';
          await retitle(w.p1, 'First');
          final page = readPage(await File(path).readAsString());
          final second = writePage(
            page.withMeta(page.meta.withTitle('Second')),
          );
          driveSilent();
          await look(w.nb, path);
          onceAfterRead(path, () {
            File(path).writeAsStringSync(second, flush: true);
            unawaited(look(w.nb, path));
          });
          answer(work);
          await realIoUntil(
            () => titleOf(w.nb, w.p1) == 'Second',
            'the second change',
          );
        });
      },
    );
  }

  test(
    'a binder file that changes while its put-off look runs is looked at again',
    () async {
      await countingIo(io, () async {
        final w = await world();
        final file = File('$work/$binderFileName');
        final text = await file.readAsString();
        String named(String t) => text.replaceFirst('"Work"', '"$t"');
        await file.writeAsString(named('First'), flush: true);
        driveSilent();
        await w.nb.filesChanged([file.path]);
        onceAfterRead(file.path, () {
          file.writeAsStringSync(named('Second'), flush: true);
          unawaited(w.nb.filesChanged([file.path]));
        });
        answer(work);
        await realIoUntil(
          () => w.nb.binders.single.title == 'Second',
          'the second change',
        );
      });
    },
  );

  test(
    'a binder copy that comes while the put-off look lists them is listed',
    () async {
      await countingIo(io, () async {
        final w = await world();
        final text = await File('$work/$binderFileName').readAsString();
        final first = File('$work/noted-binder-PC.json');
        await first.writeAsString(text, flush: true);
        driveSilent();
        await w.nb.filesChanged([first.path]);
        onceAfterRead(first.path, () {
          final second = File('$work/noted-binder-PC2.json')
            ..writeAsStringSync(text, flush: true);
          unawaited(w.nb.filesChanged([second.path]));
        });
        answer(work);
        await realIoUntil(() => w.s.copies.length == 2, 'the second copy');
      });
    },
  );

  test('ticks that overlap while the folders are asked are one tick, and the next one runs', () async {
    await countingIo(io, () async {
      final w = await world();
      final one = await checksOfOne(w.nb);
      w.nb.driveGateForTest.limit = const Duration(
        minutes: 1,
      ); // in time, however slow this machine
      driveSilent();
      final ticks = [for (var i = 0; i < 5; i++) w.nb.folderTickForTest()];
      answer(work);
      await Future.wait(ticks);
      await idle(w.nb);
      expect(checks(), one);
      await w.nb.folderTickForTest();
      expect(checks(), 2 * one);
    });
  });

  // Watchers (0316): one starts only on a fresh answer about its folder.

  // The calls that block on [folder] itself, a start of a watcher included.
  Iterable<BlockingCall> blockingOn(String folder) =>
      io.blocking.where((c) => samePath(c.path, folder));
  int starts(String folder) =>
      io.watched.where((f) => samePath(f, folder)).length;
  Future<void> watched(String folder) => realIoUntil(
    () => starts(folder) > 0,
    '$folder to be watched',
  );
  Future<Directory> made(String path) => Directory(path).create(recursive: true);
  Future<void> writeFromElsewhere(String folder, String id) =>
      File('$folder/$id.canvas').writeAsString(
        writePage(
          NotedPage.create(
            PageMeta.create(id: id, title: 'From elsewhere', order: 7),
          ),
        ),
        flush: true,
      );

  test('a watched root that falls silent, and a folder is added before any '
      'question timed out: no call that blocks on the root', () async {
    await countingIo(io, () async {
      final w = await world(watch: true);
      await watched(drive);
      await watched(work);
      await idle(w.nb);
      w.nb.driveGateForTest.limit = const Duration(minutes: 1);
      silent = (f) => samePath(f, drive);
      io.blocking.clear();
      final other = (await made('${root.path}/other')).path;
      await w.nb.addStandaloneFolder(other);
      await watched(other);
      expect(blockingOn(drive), isEmpty);
      expect(w.nb.driveGateForTest.isSilent(drive), isFalse);
      // The watchers that run go on.
      expect([starts(drive), starts(work)], [1, 1]);
      await writeFromElsewhere(work, 'ext1');
      await realIoUntil(() => metaOf(w.nb, 'ext1') != null, 'the change');
      setGate(w.nb);
      silent = (_) => false;
      open.remove(pathKey(drive))?.complete(typeNow(drive));
    });
  });

  test('a root that answered once and then falls silent is watched when it '
      'answers again, without a call before', () async {
    await countingIo(io, () async {
      final w = await world(watch: true);
      final parent = (await made('${root.path}/away')).path;
      final second = (await made('$parent/Second')).path;
      expect(await w.nb.driveGateForTest.answers(parent), isTrue);
      // no-fixed-wait: the answer gets older than the limit
      await Future<void>.delayed(const Duration(milliseconds: 100));
      silent = (f) => samePath(f, parent);
      await w.nb.addBinder(second);
      await watched(second);
      await realIoUntil(() => open.containsKey(pathKey(parent)), 'the question');
      expect(blockingOn(parent), isEmpty);
      // Another binder arrives in it before its watcher starts.
      await made('$parent/Third');
      await File('$second/$binderFileName').copy('$parent/Third/$binderFileName');
      final third = File('$parent/Third/$binderFileName');
      final id = Binder.parse(await third.readAsString()).id;
      await third.writeAsString(
        (await third.readAsString()).replaceAll(id, newId()),
        flush: true,
      );
      answer(parent);
      await watched(parent);
      await realIoUntil(
        () => w.nb.binders.any((b) => b.path.endsWith('Third')),
        'the binder that arrived',
      );
      expect(starts(parent), 1);
    });
  });

  for (final parents in [false, true]) {
    test('three folders that always answer late${parents ? ', each with a binder in it' : ''}: '
        'each is watched after its own answer, and the questions stop', () async {
      await countingIo(io, () async {
        final w = await world(watch: true);
        final folders = [
          for (var i = 1; i < 4; i++)
            (await made('${root.path}/slow$i')).path,
        ];
        final early = <String>[]; // watched before an answer
        final answered = <String>{};
        w.nb.driveGateForTest.question = (f) async {
          asked.add(f);
          if (!folders.any(isAt(f))) return typeNow(f);
          await Future<void>.delayed(
            Duration(milliseconds: 150 + 70 * folders.indexWhere(isAt(f))),
          );
          if (answered.add(pathKey(f)) && starts(f) > 0) early.add(f);
          return typeNow(f);
        };
        io.blocking.clear();
        await Future.wait([
          for (final f in folders)
            parents
                ? made('$f/Binder').then((d) => w.nb.addBinder(d.path))
                : w.nb.addStandaloneFolder(f),
        ]);
        for (final f in folders) {
          await watched(f);
        }
        expect(early, isEmpty);
        await idle(w.nb);
        await realIoUntil(
          () => !folders.any(w.nb.driveGateForTest.isSilent),
          'the last answers',
        );
        await idle(w.nb);
        final n = asked.length;
        for (final f in folders) {
          expect(starts(f), 1);
          if (parents) expect(blockingOn(f), hasLength(1), reason: 'only its watcher');
          expect(asked.where((a) => samePath(a, f)).length, lessThanOrEqualTo(8));
        }
        // no-fixed-wait: longer than any answer takes; nothing is asked in it
        await Future<void>.delayed(const Duration(milliseconds: 500));
        expect(asked, hasLength(n), reason: 'the questions stop');
      });
    });
  }

  test('a change made before a late watcher started is taken in', () async {
    await countingIo(io, () async {
      final w = await world(watch: true);
      final notes = (await made('$drive/Notes')).path;
      await writeFromElsewhere(notes, 'old1');
      await writeFromElsewhere(notes, 'old2');
      silent = (f) => samePath(f, notes);
      expect(await w.nb.driveGateForTest.answers(notes), isFalse);
      await w.nb.addStandaloneFolder(notes);
      await idle(w.nb);
      expect(metaOf(w.nb, 'old1'), isNotNull);
      expect(starts(notes), 0);
      await writeFromElsewhere(notes, 'new1');
      await File('$notes/old2.canvas').delete();
      answer(notes);
      await realIoUntil(
        () => metaOf(w.nb, 'new1') != null && metaOf(w.nb, 'old2') == null,
        'the changes',
      );
      expect(starts(notes), 1);
      expect(metaOf(w.nb, 'old1'), isNotNull);
    });
  });

  // A standalone folder with an open page (or a [binder], the open page elsewhere),
  // listed by discovery but not watched: its answers don't say that it is a folder. The
  // next folder check wants its watcher, which starts when [late] completes.
  Future<({Notebook nb, String notes, String page, Completer<Object?> late})>
  unwatched({bool binder = false}) async {
    final w = await world(watch: true);
    final notes = (await made('$drive/Notes')).path;
    final usual = w.nb.driveGateForTest.question;
    w.nb.driveGateForTest.question = (f) =>
        samePath(f, notes) ? usual(f).then((_) => null) : usual(f);
    binder ? await w.nb.addBinder(notes) : await w.nb.addStandaloneFolder(notes);
    final page = binder ? w.own : await w.nb.createPage(folderPath: notes);
    await w.nb.flush();
    await w.nb.discoverBinders();
    await idle(w.nb);
    expect(starts(notes), 0);
    final late = Completer<Object?>();
    var questions = 0;
    w.nb.driveGateForTest.question = (f) {
      if (!samePath(f, notes)) return usual(f);
      asked.add(f);
      return switch (++questions) {
        1 => Future.value(), // the folder check's
        2 => late.future,
        _ => Future.value(typeNow(f)),
      };
    };
    await w.nb.checkFolders();
    await realIoUntil(
      () => w.nb.driveGateForTest.isSilent(notes),
      'the late question',
    );
    await idle(w.nb);
    asked.clear();
    return (nb: w.nb, notes: notes, page: page, late: late);
  }

  test('a binder that arrived in a standalone folder before its late watcher '
      'started is found, and the questions stop', () async {
    await countingIo(io, () async {
      final w = await unwatched();
      await made('${w.notes}/Third');
      final text = await File('$work/$binderFileName').readAsString();
      await File('${w.notes}/Third/$binderFileName').writeAsString(
        text.replaceAll(Binder.parse(text).id, newId()),
        flush: true,
      );
      expect(w.nb.binders, hasLength(1));
      w.late.complete(FileSystemEntityType.directory);
      await realIoUntil(
        () => w.nb.binders.any((b) => b.path.endsWith('Third')),
        'the binder that arrived',
      );
      await idle(w.nb);
      expect(starts(w.notes), 1);
      final n = asked.length;
      // no-fixed-wait: longer than any answer takes; nothing is asked in it
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(asked, hasLength(n), reason: 'the questions stop');
    });
  });

  test('the open page is told of a file that arrived before the late watcher '
      'of its folder started', () async {
    await countingIo(io, () async {
      final w = await unwatched();
      expect(w.nb.currentId, w.page);
      var told = 0;
      w.nb.attachments!.addListener(() => told++);
      final assets = await made('${w.notes}/${w.page}.assets');
      await File('${assets.path}/a.png').writeAsBytes([1], flush: true);
      await idle(w.nb);
      expect(told, 0);
      w.late.complete(FileSystemEntityType.directory);
      await realIoUntil(() => told > 0, 'the page to be told');
      expect(starts(w.notes), 1);
    });
  });

  test('a late watcher of a binder asks for no other folder, nor for the '
      'attachments of a page elsewhere', () async {
    await countingIo(io, () async {
      final w = await unwatched(binder: true);
      w.late.complete(FileSystemEntityType.directory);
      await watched(w.notes);
      await idle(w.nb);
      expect(asked.where((f) => !samePath(f, w.notes)), isEmpty);
    });
  });

  test('a folder that answers "not there" is not watched, nor asked again '
      'before the next pass', () async {
    await countingIo(io, () async {
      final w = await world(watch: true);
      final parent = (await made('${root.path}/away')).path;
      final second = (await made('$parent/Second')).path;
      final usual = w.nb.driveGateForTest.question;
      w.nb.driveGateForTest.question = (f) => samePath(f, parent)
          ? usual(f).then((_) => FileSystemEntityType.notFound)
          : usual(f);
      await w.nb.addBinder(second);
      await watched(second);
      await idle(w.nb);
      expect(asked, contains(isPath(parent)));
      expect(blockingOn(parent), isEmpty);
      final n = asked.where((f) => samePath(f, parent)).length;
      // no-fixed-wait: nothing is asked in it
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(asked.where((f) => samePath(f, parent)), hasLength(n));
      // There again: the next pass asks.
      w.nb.driveGateForTest.question = usual;
      await w.nb.checkFolders();
      await watched(parent);
    });
  });

  test("a question about a file doesn't say that its folder is there: the "
      'watcher asks once more', () async {
    await countingIo(io, () async {
      final w = await world(watch: true);
      final notes = (await made('$drive/Notes')).path;
      final file = Completer<Object?>();
      final gate = w.nb.driveGateForTest;
      unawaited(gate.whenAnswered(notes, () => file.future));
      await w.nb.addStandaloneFolder(notes);
      expect(starts(notes), 0);
      expect(asked.where((f) => samePath(f, notes)), isEmpty);
      file.complete(FileSystemEntityType.file);
      await watched(notes);
      expect(starts(notes), 1);
    });
  });

  // The tick has three parts (0316): the folder check, the inboxes and iCloud.

  // Another program adds an entry to the inbox file of the binder at [folder].
  Future<void> append(String folder, String body) async {
    final f = File('$folder/Inbox.md');
    final text = await f.exists()
        ? await f.readAsString()
        : '$inboxHeaderLine\n\n';
    await f.writeAsString(
      '$text## 2027-01-01 10:00 · Codex\n\n$body\n\n',
      flush: true,
    );
  }

  // [world] with a second binder, on a drive that always answers. Each has one
  // entry in its inbox, which was read.
  Future<({Notebook nb, String p1, String other})> twoInboxes({
    bool watch = false,
    Duration interval = Duration.zero,
  }) async {
    final w = await world(watch: watch, interval: interval);
    final other = (await Directory('${root.path}/Other').create()).path;
    await w.nb.addBinder(other);
    for (final f in [work, other]) {
      await append(f, 'first');
      await w.nb.refreshInbox(f);
      expect(w.nb.inboxCount(f), 1);
    }
    return (nb: w.nb, p1: w.p1, other: other);
  }

  test("the folder timer, one drive silent: another binder's inbox is followed, "
      'and nothing blocks', () async {
    await countingIo(io, () async {
      final w = await twoInboxes(
        watch: true,
        interval: const Duration(milliseconds: 50),
      );
      driveSilent();
      await realIoUntil(() => open.containsKey(pathKey(work)), 'the silent question');
      await realIoUntil(
        () => w.nb.driveGateForTest.isSilent(work),
        'the drive to be silent',
      );
      io.blocking.clear();
      await append(work, 'on the silent drive');
      for (var n = 2; n < 5; n++) {
        await append(w.other, 'entry $n');
        await realIoUntil(
          () => w.nb.inboxCount(w.other) == n,
          'entry $n of the other binder',
        );
      }
      expect(open, contains(pathKey(work)), reason: 'still silent');
      expect(w.nb.inboxCount(work), 1);
      expect(io.blockingIn(drive), isEmpty);
      answer(work);
      await realIoUntil(
        () => w.nb.inboxCount(work) == 2,
        'the inbox of the drive that answers',
      );
    });
  });

  test('a silent drive answers after many ticks: one folder check, and its inbox '
      'is read once', () async {
    await countingIo(io, () async {
      final w = await twoInboxes();
      await idle(w.nb);
      final one = await checksOfOne(w.nb);
      driveSilent();
      await append(work, 'second');
      for (var i = 0; i < 4; i++) {
        await w.nb.folderTickForTest();
      }
      await append(w.other, 'second');
      await w.nb.folderTickForTest();
      await realIoUntil(
        () => w.nb.inboxCount(w.other) == 2,
        'the inbox of the other binder',
      );
      expect(checks(), 0, reason: 'the folder check is put off');
      expect(asked.where((f) => samePath(f, work)), hasLength(1));
      answer(work);
      await realIoUntil(
        () => checks() > 0 && w.nb.inboxCount(work) == 2,
        'the tick that was put off',
      );
      await idle(w.nb);
      await w.nb.inboxTickForTest();
      expect(checks(), one);
      // The other inbox changed once too, and was read once while this one waited.
      expect(
        io.reads('$work/Inbox.md'),
        allOf(greaterThan(0), io.reads('${w.other}/Inbox.md')),
        reason: 'one reading',
      );
    });
  });

  test('a folder check that hangs halfway: later ticks still read the inboxes', () async {
    await countingIo(io, () async {
      final w = await twoInboxes();
      await idle(w.nb);
      final hold = Completer<void>();
      final hanging = w.nb.runOnChainForTest(() => hold.future);
      final ticks = [w.nb.folderTickForTest()]; // answered, and waits
      for (var n = 2; n < 4; n++) {
        await append(w.other, 'entry $n');
        ticks.add(w.nb.folderTickForTest());
        await realIoUntil(
          () => w.nb.inboxCount(w.other) == n,
          'entry $n during the check',
        );
      }
      hold.complete();
      await hanging;
      await Future.wait(ticks);
      await idle(w.nb);
    });
  });

  group('the scan for iCloud versions', () {
    late IcloudWorld cloud;
    late Notebook nb;
    late FakeClock clock;

    setUp(() async {
      cloud = IcloudWorld();
      await cloud.init();
      clock = cloud.clock = FakeClock();
    });
    tearDown(() => cloud.dispose());

    // A notebook in iCloud with a binder on the drive, and a version of its page
    // that no event told of. The scan is due two minutes later.
    Future<void> missedVersion({Duration interval = Duration.zero}) async {
      final f = await cloud.picked();
      nb = cloud.notebook(f, folderCheck: interval);
      await nb.load();
      await nb.discoveryIdle;
      await nb.addBinder(work);
      await nb.flush();
      setGate(nb);
      await f.landAllVersions();
      final path = cloud.path('${nb.currentId!}.canvas');
      final page = readPage(await File(path).readAsString());
      cloud.channel.addVersion(
        path,
        utf8.encode(writePage(page.withMeta(page.meta.withTitle('Theirs')))),
      );
    }

    test('goes on while an ordinary folder is silent', () async {
      await missedVersion(interval: const Duration(milliseconds: 50));
      driveSilent();
      await realIoUntil(
        () => nb.driveGateForTest.isSilent(work),
        'the drive to be silent',
      );
      final scans = cloud.channel.withVersionsCalls.length;
      clock.advance(const Duration(minutes: 2));
      await realIoUntil(
        () => cloud.channel.withVersionsCalls.length > scans,
        'the scan',
      );
      expect(open, contains(pathKey(work)), reason: 'still silent');
      answer(work);
    });

    test('waits for a silent iCloud folder, and then runs', () async {
      await countingIo(io, () async {
        await missedVersion();
        clock.advance(const Duration(minutes: 2));
        final drive = cloud.drive.path;
        silent = (f) => samePath(f, drive);
        final scans = cloud.channel.withVersionsCalls.length;
        io.blocking.clear();
        await nb.folderTickForTest();
        await nb.folderTickForTest();
        expect(io.blockingIn(drive), isEmpty);
        expect(cloud.channel.withVersionsCalls, hasLength(scans));
        answer(drive);
        await realIoUntil(
          () => cloud.channel.withVersionsCalls.length > scans,
          'the scan',
        );
      });
    });
  });
  test(
    "one silent binder doesn't keep another binder's inbox from being read",
    () async {
      await countingIo(io, () async {
        final w = await world();
        final other = await Directory('${root.path}/Other').create();
        final s = await w.nb.addBinder(other.path);
        await w.nb.refreshInbox(
          work,
        ); // read and not tidied yet: a tidy would touch the drive
        await idle(w.nb);
        driveSilent();
        asked.clear();
        io.blocking.clear();
        await w.nb.inboxTickForTest();
        expect(io.blockingIn(drive), isEmpty);
        expect(
          io.blockingIn(other.path),
          isNotEmpty,
          reason: 'its inbox is looked at',
        );
        // One that isn't read isn't asked.
        await Directory(other.path).rename(awayFrom(other.path));
        answer(work);
        await realIoUntil(
          () => w.nb.driveGateForTest.heardFrom(work),
          'the drive to answer',
        );
        await w.nb.checkFolders();
        await realIoUntil(() => s.missing, 'the binder to be missing');
        expect(w.nb.binders.map((b) => b.path), contains(isPath(other.path)));
        await idle(w.nb);
        asked.clear();
        await w.nb.inboxTickForTest();
        expect(asked, isNot(contains(isPath(other.path))));
      });
    },
  );

  test('a forced look at a binder file that is kept is not replaced by a plain one', () async {
    await countingIo(io, () async {
      final w = await world();
      var taken = 0;
      w.nb.binderHook = (point, path) async {
        if (point == 'adopted') taken++;
      };
      final file = '$work/$binderFileName';
      await w.nb.checkBinderFile(file);
      expect(
        taken,
        0,
        reason: 'a plain look at an unchanged file takes nothing',
      );
      driveSilent();
      await w.nb.checkBinderFile(file, force: true);
      await w.nb.checkBinderFile(file);
      expect(taken, 0);
      answer(work);
      await realIoUntil(() => taken > 0, 'the forced look');
      await idle(w.nb);
      expect(taken, 1);
    });
  });

  test('a change event of a cloud folder waits for its silent drive', () async {
    final cloud = IcloudWorld();
    await cloud.init();
    addTearDown(cloud.dispose);
    await countingIo(io, () async {
      final f = await cloud.picked();
      final nb = cloud.notebook(f);
      setGate(nb);
      await nb.load();
      await idle(nb);
      final page = File(cloud.path('ext1.canvas'));
      await page.writeAsString(
        writePage(
          NotedPage.create(PageMeta.create(id: 'ext1', title: 'E', order: 5)),
        ),
        flush: true,
      );
      silent = (f) => samePath(f, cloud.drive.path);
      io.blocking.clear();
      f.onChanged!(page.path, null);
      await realIoUntil(
        () => nb.driveGateForTest.isSilent(cloud.drive.path),
        'the event to ask the drive',
      );
      await idle(nb);
      expect(
        io.blocking.where((c) => samePath(c.path, page.path)),
        isEmpty,
      );
      answer(cloud.drive.path);
      await realIoUntil(
        () => metaOf(nb, 'ext1') != null,
        'the page to be listed',
      );
      await idle(nb);

      // It changes again while such a look runs.
      String titled(String t) => writePage(
        NotedPage.create(PageMeta.create(id: 'ext1', title: t, order: 5)),
      );
      await page.writeAsString(titled('First'), flush: true);
      silent = (f) => samePath(f, cloud.drive.path);
      f.onChanged!(page.path, null);
      await realIoUntil(
        () => nb.driveGateForTest.isSilent(cloud.drive.path),
        'the event to ask the drive',
      );
      await idle(nb);
      onceAfterRead(page.path, () {
        page.writeAsStringSync(titled('Second'), flush: true);
        f.onChanged!(page.path, null);
      });
      answer(cloud.drive.path);
      await realIoUntil(
        () => titleOf(nb, 'ext1') == 'Second',
        'the second change',
      );
    });
  });

  group('binder folders on a silent drive:', () {
    test('a binder renamed while Noted was closed is looked for beside its folder only once the drive answers', () async {
      await countingIo(io, () async {
        final w = await world();
        w.nb.dispose();
        Directory(work).renameSync('$drive/Renamed');
        silent = (f) => samePath(f, drive);
        final nb = make();
        await nb.load();
        await realIoUntil(() => nb.driveGateForTest.isSilent(drive), 'the silence');
        await realIoPause(200); // no-fixed-wait: nothing says that nothing happens
        expect(nb.binders.single.missing, isTrue);
        expect(io.blockingIn(drive).where((c) => '${c.stack}'.contains('_findRenamed')), isEmpty);
        answer(drive);
        await nb.checkFolders();
        await realIoUntil(() => !nb.binders.single.missing, 'the binder to be found');
        expect(samePath(nb.binders.single.path, '$drive/Renamed'), isTrue);
      });
    });
    test('its folder keeps its name and the reason says why; the command works once it answers', () async {
      await countingIo(io, () async {
        // Its folder has a name of its own, so only the command renames it.
        File('$work/$binderFileName').writeAsStringSync(Binder.create(id: 'cccccccccccccccc', title: 'Garden', color: 'red').write());
        final w = await world();
        driveSilent();
        io.blocking.clear();
        await expectLater(
          w.nb.renameBinderFolderToTitle(work),
          throwsA(isA<NotebookException>().having((e) => e.message, 'message', KeepsName.noAnswer)),
        );
        expect(w.nb.binderFolderRenameReason(work), (text: KeepsName.noAnswer, passes: true));
        expect(io.blockingIn(work), isEmpty);
        answer(work);
        await realIoUntil(() => !w.nb.driveGateForTest.isSilent(work), 'the answer');
        expect(w.nb.binderFolderRenameReason(work), isNull);
        await w.nb.renameBinderFolderToTitle(work);
        expect(samePath(w.nb.binders.single.path, '$drive/Garden'), isTrue);
      });
    });

    test('a rename that waits its turn is asked again there, and by itself tried once it answers', () async {
      await countingIo(io, () async {
        final fresh = (await Directory('$drive/New binder').create()).path;
        final w = await world();
        await w.nb.addBinder(fresh);
        await idle(w.nb);
        // Silent from the question of the rename's turn on.
        silent = (f) => samePath(f, fresh) && '${StackTrace.current}'.contains('_renameNow');
        await w.nb.updateBinder(fresh, title: 'Garden');
        await realIoUntil(() => w.nb.driveGateForTest.isSilent(fresh), 'the silence');
        io.blocking.clear();
        await realIoPause(200); // no-fixed-wait: nothing says that nothing happens
        expect(io.blockingIn(fresh), isEmpty);
        expect(Directory(fresh).existsSync(), isTrue);
        answer(fresh);
        await realIoUntil(() => !w.nb.driveGateForTest.isSilent(fresh), 'the answer');
        await w.nb.checkFolders();
        await realIoUntil(() => w.nb.binders.any((b) => samePath(b.path, '$drive/Garden')), 'the rename');
      });
    });

    test('a page title is not taken for one whose folder is gone', () async {
      await countingIo(io, () async {
        final w = await world();
        await w.nb.open(w.p1);
        await idle(w.nb);
        driveSilent();
        unawaited(w.nb.driveGateForTest.answers(work));
        await realIoUntil(() => w.nb.driveGateForTest.isSilent(work), 'the silence');
        io.blocking.clear();
        expect(w.nb.titleFolderGone(w.p1), isFalse);
        expect(io.blockingIn(work), isEmpty);
        answer(work);
      });
    });

    test('a title kept for a page that went with its folder is not given up before the drive answers', () async {
      await countingIo(io, () async {
        final w = await world();
        final said = <String>[];
        final sub = w.nb.attachmentNotices.listen(said.add);
        addTearDown(sub.cancel);
        final away = Directory('${root.path}/away');
        Directory(work).renameSync(away.path);
        await w.nb.checkFolders();
        expect(w.nb.holdTitle(w.p1, 'Typed', titleOf(w.nb, w.p1)!), isTrue);
        File('${away.path}/${w.p1}.canvas').deleteSync();
        away.renameSync(work);
        silent = (f) => samePath(f, work) && '${StackTrace.current}'.contains('_pageGone');
        await w.nb.checkFolders();
        await realIoUntil(() => w.nb.driveGateForTest.isSilent(work), 'the silence');
        await realIoPause(200); // no-fixed-wait: nothing says that nothing happens
        expect(said, isEmpty);
        answer(work);
        await realIoUntil(() => !w.nb.driveGateForTest.isSilent(work), 'the answer');
        await w.nb.checkFolders();
        await realIoUntil(() => said.isNotEmpty, 'the notice');
        expect(said.single, contains('The title "Typed" wasn\'t used'));
      });
    });
  });
}
