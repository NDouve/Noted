// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A test that hangs fails after 3 minutes instead of holding the run.
@Timeout(Duration(minutes: 5))
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/device_storage.dart' show initDeviceStorage, resetDeviceStorage;
import 'package:noted/src/notebook.dart';
import 'package:noted/src/recovery_lock.dart';
import 'package:noted/src/recovery_store.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_core/src/storage/dataless.dart' show debugMarkDataless, debugUnmarkDataless;
import 'package:noted_core/src/storage/exclusive_move.dart' show debugNoFolderIdentity;
import 'support/notebook_folder.dart';

// Task 6a, Part A: a binder folder Noted names at creation is made only by
// createFolderExclusive, and nothing is adopted, listed or re-made after it.
void main() {
  late Directory root;
  late Directory pages;
  late File binders;
  late File settingsFile;
  late List<Notebook> opened;
  late List<AppSettings> openedSettings;
  String? pickAnswer;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_folder_create');
    pages = Directory('${root.path}/pages');
    binders = File('${root.path}/app/binders.json');
    settingsFile = File('${root.path}/app/settings.json');
    opened = [];
    openedSettings = [];
    pickAnswer = null;
  });

  tearDown(() async {
    for (final nb in opened) {
      await nb.flush();
      nb.dispose();
    }
    for (final s in openedSettings) {
      s.dispose();
    }
    await deleteTestFolder(root);
  });

  Notebook make({RecoveryLock? lock}) {
    final s = AppSettings(settingsFile);
    openedSettings.add(s);
    final nb = Notebook(
      PageStore(pages),
      buildModules(),
      saveDelay: Duration.zero,
      bindersFile: binders,
      settings: s,
      recoveryLock: lock,
      pickFolder: () async => pickAnswer,
      folderCheckInterval: Duration.zero,
    );
    opened.add(nb);
    return nb;
  }

  Directory binderRoot() => Directory('${root.path}/app/binders');
  Directory appTemplates() => Directory('${root.path}/app/templates');
  String last(String p) => p.split(RegExp(r'[\\/]')).last;

  /// A binder template with one page and one file in that page's assets.
  Future<NotedTemplate> templateWithAsset(Notebook nb, {String name = 'Tpl', String file = 'a.bin'}) async {
    final src = await Directory('${root.path}/Src').create();
    final b = await nb.addBinder(src.path);
    await nb.createPage(binderPath: b.path);
    final t = await nb.saveBinderAsTemplate(b.path, name: name);
    final assets = Directory('${appTemplates().path}/${t.id}.assets/${t.pages.first.id}')..createSync(recursive: true);
    File('${assets.path}/$file').writeAsBytesSync([1, 2, 3]);
    await nb.removeBinder(b.path);
    return t;
  }

  group('creation is exclusive and never re-makes the folder', () {
    test('1. a name taken between the check and the make gives the next number', () async {
      final nb = make();
      await nb.load();
      final taken = Directory('${binderRoot().path}/New binder');
      nb.beforeCreateFolder = (path) async {
        if (taken.existsSync()) return;
        taken.createSync(recursive: true);
        File('${taken.path}/keep.txt').writeAsStringSync('k');
      };
      final s = await nb.createBinder();
      expect(last(s.path), 'New binder 2');
      expect(File('${taken.path}/keep.txt').readAsStringSync(), 'k');
      expect(File('${taken.path}/$binderFileName').existsSync(), isFalse);
      expect(nb.binders, hasLength(1));
    });

    test('2. a binder file that arrives before the first write is refused and left', () async {
      final nb = make();
      await nb.load();
      final foreign = Binder.create(title: 'Foreign', color: binderPalette[0]);
      late File file;
      var dropped = false;
      nb.binderHook = (point, path) async {
        if (dropped || (point != 'made' && point != 'recheck')) return;
        dropped = true;
        file = File('$path/$binderFileName')..writeAsStringSync(foreign.write());
      };
      await expectLater(nb.createBinder(), throwsA(isA<NotebookException>()));
      expect(file.readAsStringSync(), foreign.write());
      expect(nb.binders, isEmpty);
    });

    test('3. a folder removed after it was made is refused, not re-made or listed', () async {
      final nb = make();
      await nb.load();
      late String made;
      nb.binderHook = (point, path) async {
        if (point != 'made') return;
        made = path;
        Directory(path).deleteSync();
      };
      await expectLater(nb.createBinder(), throwsA(isA<NotebookException>()));
      expect(Directory(made).existsSync(), isFalse);
      expect(nb.binders, isEmpty);
    });

    test('4. the same for a template with files: refused, nothing re-made or listed', () async {
      final nb = make();
      await nb.load();
      final t = await templateWithAsset(nb);
      late String made;
      nb.binderHook = (point, path) async {
        if (point != 'pages-written') return;
        made = path;
        Directory(path).deleteSync(recursive: true);
      };
      await expectLater(nb.createBinderFromTemplateInDefault(t), throwsA(isA<NotebookException>()));
      expect(Directory(made).existsSync(), isFalse);
      expect(nb.binders, isEmpty);
    });
  });

  NotedPage stray() => NotedPage.create(PageMeta.create(id: 'eeeeeeeeeeeeeeee', title: 'Waits', order: 0));

  List<File> files(Directory d) => [
    for (final e in d.listSync(followLinks: false))
      if (e is File) e,
  ];

  group('the recovery rule (C2a)', () {
    test('5. an entry kept under an absent folder reserves it, and a restart replays nothing into the new binder', () async {
      final nb = make();
      await nb.load();
      final absent = '${nb.defaultBinderFolderPath}${Platform.pathSeparator}Work';
      await nb.recoveryStoreForTest!.write(folder: absent, page: stray(), baseText: null, time: DateTime.now());
      final s = await nb.createBinder(name: 'Work');
      expect(last(s.path), 'Work 2');
      expect(Directory(absent).existsSync(), isFalse);
      await nb.flush();
      nb.dispose();
      opened.remove(nb);
      final again = make();
      await again.load();
      await again.recoverNowForTest();
      expect(Directory(absent).existsSync(), isFalse, reason: 'nothing replays into the absent folder');
      expect([for (final f in files(Directory(s.path))) last(f.path)], [binderFileName]);
    });

    test('6. an entry unreadable for the moment reserves its name by its file name; an undecodable name reserves nothing (0280)', () async {
      final nb = make();
      await nb.load();
      final absent = '${nb.defaultBinderFolderPath}${Platform.pathSeparator}Work';
      final e = await nb.recoveryStoreForTest!.write(folder: absent, page: stray(), baseText: null, time: DateTime.now());
      final good = e.file.readAsStringSync();
      e.file.writeAsStringSync('{ not an entry');
      final s = await nb.createBinder(name: 'Work');
      expect(last(s.path), 'Work 2');
      e.file.writeAsStringSync(good);
      await nb.recoverNowForTest();
      expect(Directory(absent).existsSync(), isFalse);
      expect([for (final f in files(Directory(s.path))) last(f.path)], [binderFileName], reason: 'nothing landed in the new binder');
      // A damaged file whose name says nothing about its folder can't be replayed
      // anywhere, so it reserves no name and refuses nothing.
      final junk = File('${nb.recoveryStoreForTest!.directory.path}/zzz.entry')..writeAsStringSync('{ not an entry');
      expect(last((await nb.createBinder(name: 'Other')).path), 'Other');
      expect(junk.readAsStringSync(), '{ not an entry', reason: 'left as it is');
    });

    // Codex discovery 3, R-8 (D-8): on mobile an entry file that can't be read
    // right now may be an old app container's entry for any folder.
    group('on mobile, an entry that can\'t be read right now (D-8)', () {
      Future<void> mobile() async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        addTearDown(() {
          debugDefaultTargetPlatformOverride = null;
          resetDeviceStorage();
        });
        resetDeviceStorage();
        final docs = Directory('${root.path}/Containers/NEW/Documents')..createSync(recursive: true);
        await initDeviceStorage(documents: () async => docs, cache: () async => docs, support: () async => docs);
      }

      // Makes [f] unreadable until the returned call: locked (Windows) or mode 000.
      void Function() unreadable(File f) {
        if (Platform.isWindows) {
          final raf = f.openSync(mode: FileMode.append)..lockSync(FileLock.exclusive);
          return () {
            raf.unlockSync();
            raf.closeSync();
          };
        }
        Process.runSync('chmod', ['000', f.path]);
        return () => Process.runSync('chmod', ['644', f.path]);
      }

      for (final how in ['held (an I/O error)', 'not downloaded']) {
        test('$how: New binder is refused with the retryable notice; once it reads, other names are free', () async {
          final nb = make();
          await nb.load();
          // As an old app container's entry: its name hashes a path no folder here has.
          final old = '${root.path}/Containers/OLD/Documents/Noted/binders/Other';
          final e = await nb.recoveryStoreForTest!.write(folder: old, page: stray(), baseText: null, time: DateTime.now());
          await mobile();
          void Function() restore;
          if (how.startsWith('held')) {
            restore = unreadable(e.file);
          } else {
            debugMarkDataless(e.file.path);
            restore = () => debugUnmarkDataless(e.file.path);
          }
          try {
            await expectLater(
              nb.createBinder(name: 'Other'),
              throwsA(isA<NotebookException>().having((x) => x.message, 'message', contains("Kept edits can't be checked right now"))),
            );
            expect(Directory('${binderRoot().path}/Other').existsSync(), isFalse, reason: 'no folder made');
          } finally {
            restore();
          }
          expect(e.file.existsSync(), isTrue, reason: 'the entry is left as it is');
          expect(last((await nb.createBinder(name: 'Plain')).path), 'Plain', reason: 'a readable entry for another folder blocks nothing');
        });
      }

      test('malformed content is ignored: New binder goes on', () async {
        final nb = make();
        await nb.load();
        final old = '${root.path}/Containers/OLD/Documents/Noted/binders/Other';
        final e = await nb.recoveryStoreForTest!.write(folder: old, page: stray(), baseText: null, time: DateTime.now());
        e.file.writeAsStringSync('{ not an entry');
        await mobile();
        expect(last((await nb.createBinder(name: 'Plain')).path), 'Plain');
        expect(e.file.readAsStringSync(), '{ not an entry', reason: 'left as it is');
      });
    });

    test('7a. a failed first listing is not what creation relies on: its own listing reserves the entry', () async {
      final nb = make();
      await nb.load();
      final absent = '${nb.defaultBinderFolderPath}${Platform.pathSeparator}Work';
      await nb.recoveryStoreForTest!.write(folder: absent, page: stray(), baseText: null, time: DateTime.now());
      var fail = true;
      nb.recoveryStoreForTest!.hook = (point) async {
        if (point == 'list' && fail) {
          fail = false;
          throw const FileSystemException('read failed');
        }
      };
      await nb.recoverNowForTest(); // the replay's listing throws
      expect(fail, isFalse);
      final s = await nb.createBinder(name: 'Work');
      expect(last(s.path), 'Work 2');
    });

    test('7b. with the recovery lock unavailable creation is refused with its message; with it back, the next number', () async {
      // Held by another process, as the lock reports it. Two locks in one process
      // don't conflict on POSIX (CI 7b), so the other holder is stood in for here.
      final mine = _HeldElsewhere(File('${root.path}/recovery.lock'));
      addTearDown(mine.releaseForTest);
      final nb = make(lock: mine);
      await nb.load();
      final absent = '${nb.defaultBinderFolderPath}${Platform.pathSeparator}Work';
      await RecoveryStore(Directory('${root.path}/app/recovery')).write(folder: absent, page: stray(), baseText: null, time: DateTime.now());
      await expectLater(
        nb.createBinder(name: 'Work'),
        throwsA(isA<NotebookException>().having((x) => x.message, 'message', startsWith("Kept edits can't be checked right now"))),
      );
      expect(Directory(absent).existsSync(), isFalse);
      expect(nb.binders, isEmpty);
      mine.elsewhere = false;
      final s = await nb.createBinder(name: 'Work');
      expect(last(s.path), 'Work 2');
    });
  });

  group('name rules', () {
    test('8a. a folder that differs only in case is taken', () async {
      final nb = make();
      await nb.load();
      Directory('${binderRoot().path}/work').createSync(recursive: true);
      expect(last((await nb.createBinder(name: 'Work')).path), 'Work 2');
    });

    test('8b. the budget keeps the longest path inside the folder under 260, a template file path included (N9)', () async {
      final nb = make();
      await nb.load();
      nb.budgetOnAnyPlatformForTest = true;
      var deep = binderRoot().path;
      Directory(deep).createSync(recursive: true);
      deep = '$deep/${'d' * (175 - deep.length - 1)}';
      Directory(deep).createSync(recursive: true);
      await nb.setDefaultBinderFolder(deep);
      final parentLength = nb.defaultBinderFolderPath.length;
      final plain = await nb.createBinder(name: 'T' * 120);
      expect(last(plain.path).length, 259 - parentLength - 1 - (binderFileName.length + 1));
      // A template whose files sit under long names leaves less room.
      final t = await templateWithAsset(nb, name: 'T' * 120, file: '${'f' * 30}.bin');
      final made = await nb.createBinderFromTemplateInDefault(t);
      final inside = 'x' * 16;
      final assetPath = '$inside.assets'.length + 1 + 34;
      expect(last(made.path).length, 259 - parentLength - 1 - (assetPath + 1));
      expect(File('${made.path}/${made.tree.roots.single.id}.assets/${'f' * 30}.bin').existsSync(), isTrue);
    });

    test('8c. 999 taken names refuse, and an unlistable parent refuses at once (N10)', () async {
      final nb = make();
      await nb.load();
      final dir = binderRoot()..createSync(recursive: true);
      nb.listFolderForTest = (d) => Stream.fromIterable([
        for (var n = 1; n <= 999; n++) Directory('${d.path}/${n == 1 ? 'New binder' : 'New binder $n'}'),
      ]);
      await expectLater(
        nb.createBinder(),
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains('no free name'))),
      );
      var calls = 0;
      nb.listFolderForTest = (d) {
        calls++;
        throw const FileSystemException('denied');
      };
      await expectLater(
        nb.createBinder(),
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', "Noted can't list the default binder folder.")),
      );
      expect(calls, 1);
      expect(dir.listSync(), isEmpty);
    });

    test('8d. a listed binder whose folder is gone, and the default page folder, reserve their names (S8)', () async {
      final nb = make();
      await nb.load();
      final first = await nb.createBinder();
      Directory(first.path).deleteSync(recursive: true);
      expect(last((await nb.createBinder()).path), 'New binder 2');
      final pagesFolder = '${binderRoot().path}/Pages';
      openedSettings.single.defaultPageFolder = pagesFolder;
      expect(last((await nb.createBinder(name: 'Pages')).path), 'Pages 2');
      expect(Directory(pagesFolder).existsSync(), isFalse);
    });

    test('8e. with no room left for a name, creation is refused (R-12)', () async {
      final nb = make();
      await nb.load();
      nb.budgetOnAnyPlatformForTest = true;
      var deep = binderRoot().path;
      Directory(deep).createSync(recursive: true);
      deep = '$deep/${'d' * (243 - deep.length - 1)}';
      Directory(deep).createSync(recursive: true);
      await nb.setDefaultBinderFolder(deep);
      await expectLater(
        nb.createBinder(name: '...'),
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains('too long for a name'))),
      );
      expect(Directory(deep).listSync(), isEmpty);
    });
  });

  group('concurrency and claims', () {
    test('9. two creations at once give two names, each listed once, and the queue is free after', () async {
      final nb = make();
      await nb.load();
      final both = await Future.wait([nb.createBinder(), nb.createBinder()]).timeout(const Duration(seconds: 10));
      expect(both.map((s) => last(s.path)).toList()..sort(), ['New binder', 'New binder 2']);
      expect(nb.binders, hasLength(2));
      await nb.checkFolders().timeout(const Duration(seconds: 10));
    });

    test('10. a folder being made into a binder is not added by hand', () async {
      final nb = make();
      await nb.load();
      Object? thrown;
      nb.binderHook = (point, path) async {
        if (point != 'made') return;
        try {
          await nb.addBinder(path);
        } on Object catch (e) {
          thrown = e;
        }
      };
      await nb.createBinder();
      expect(thrown, isA<NotebookException>().having((e) => e.message, 'message', contains('being made into a binder')));
      expect(nb.binders, hasLength(1));
    });
  });

  group('entry points, listed locations and kills (pre-merge round)', () {
    test('11. New binder in another folder… and Open binder… refuse a folder being made into a binder', () async {
      final nb = make();
      await nb.load();
      final t = await templateWithAsset(nb);
      final thrown = <String, Object?>{};
      nb.binderHook = (point, path) async {
        pickAnswer = path;
        if (point == 'made') {
          try {
            await nb.newBinderInFolder();
          } on Object catch (e) {
            thrown['newBinderInFolder'] = e;
          }
        }
        // Past the binder file (C5), still unlisted: the file exists, so Open binder… gets as far as the add.
        if (point == 'pages-written') {
          try {
            await nb.openBinder();
          } on Object catch (e) {
            thrown['openBinder'] = e;
          }
        }
      };
      final made = await nb.createBinderFromTemplateInDefault(t);
      for (final k in ['newBinderInFolder', 'openBinder']) {
        expect(thrown[k], isA<NotebookException>().having((e) => e.message, 'message', contains('being made into a binder')), reason: k);
      }
      expect(nb.binders.map((b) => b.path), [made.path]);
    });

    test('12. a move and a folder check while a folder is claimed and not yet listed leave it alone', () async {
      final nb = make();
      await nb.load();
      final t = await templateWithAsset(nb);
      final src = await Directory('${root.path}/Src2').create();
      final from = await nb.addBinder(src.path);
      final page = await nb.createPage(binderPath: from.path);
      await nb.flush();
      var listedEarly = true;
      String? claimed;
      nb.binderHook = (point, path) async {
        if (point != 'pages-written') return;
        claimed = path;
        final before = [for (final f in Directory(path).listSync()) last(f.path)]..sort();
        await nb.moveToFolder(page, nb.defaultFolderPath);
        await nb.checkFolders();
        await nb.discoverBinders(); // a discovery pass over the default folder while it is claimed
        await nb.discoveryIdle;
        listedEarly = nb.binders.any((b) => b.path.toLowerCase() == path.toLowerCase());
        expect([for (final f in Directory(path).listSync()) last(f.path)]..sort(), before, reason: 'the claimed folder was not touched');
      };
      final made = await nb.createBinderFromTemplateInDefault(t);
      expect(listedEarly, isFalse, reason: 'not listed before the add');
      expect(made.path, claimed);
      expect(nb.binders.where((b) => b.path == made.path), hasLength(1));
      expect(File('${nb.defaultFolderPath}/$page.canvas').existsSync(), isTrue, reason: 'the move landed in the default folder');
    });
  });

  group('kills: a restart equals an uninterrupted run (K1, K2, K3)', () {
    final id16 = RegExp('[0-9a-f]{16}');

    // What a restarted notebook shows of the one binder that was made, with ids
    // replaced (they differ per run) after checking the id is the file's own.
    Future<Map<String, Object?>> restarted() async {
      final nb = make();
      await nb.load();
      await nb.discoveryIdle;
      await nb.recoverNowForTest();
      final b = nb.binders.single;
      final onDisk = Binder.parse(File('${b.path}/$binderFileName').readAsStringSync());
      String norm(String s) => s.replaceAll(id16, 'ID').replaceAll(RegExp(r'"created":\d+'), '"created":T');
      return {
        'idIsTheFiles': b.binder!.id == onDisk.id,
        'folder': last(b.path),
        'files': [for (final f in Directory(b.path).listSync()) last(f.path)]..sort(),
        'binderFile': norm(onDisk.write()),
        'tree': [for (final r in b.tree.roots) r.title],
        'bindersJson': norm(binders.readAsStringSync()),
        'recoveryEntries': nb.recoveryStoreForTest!.indexEntries.length,
      };
    }

    void resetDisk() {
      binderRoot().deleteSync(recursive: true);
      binders.deleteSync();
    }

    // Runs New binder in a notebook that is killed (abandoned, never unwound)
    // the first time [point] is reached, then returns the restarted state.
    Future<Map<String, Object?>> killedAt(String point) async {
      final nb = make();
      await nb.load();
      final hit = Completer<void>();
      nb.binderHook = (p, path) async {
        if (p != point || hit.isCompleted) return;
        hit.complete();
        final gone = Completer<void>(); // never completed during the test: the process is gone
        addTearDown(() => gone.complete());
        await gone.future;
      };
      unawaited(nb.createBinder().then<void>((_) {}, onError: (_) {}));
      await hit.future.timeout(const Duration(seconds: 10));
      opened.remove(nb);
      nb.dispose();
      return restarted();
    }

    Future<Map<String, Object?>> control() async {
      final nb = make();
      await nb.load();
      await nb.createBinder();
      await nb.flush();
      opened.remove(nb);
      nb.dispose();
      final s = await restarted();
      resetDisk();
      return s;
    }

    test('K2. killed after the binder file was published (C5), before it was listed', () async {
      final want = await control();
      final got = await killedAt('recheck');
      expect(got, want);
    });

    test('K3. killed after the binder was listed and binders.json saved (J2)', () async {
      final want = await control();
      final got = await killedAt('listed');
      expect(got, want);
    });

    test('K1. killed after the folder was made (C3): no binder, the empty folder untouched, and the next is "New binder 2"', () async {
      final nb = make();
      await nb.load();
      final hit = Completer<void>();
      late String made;
      nb.binderHook = (p, path) async {
        if (p != 'made') return;
        made = path;
        hit.complete();
        final gone = Completer<void>();
        addTearDown(() => gone.complete());
        await gone.future;
      };
      unawaited(nb.createBinder().then<void>((_) {}, onError: (_) {}));
      await hit.future.timeout(const Duration(seconds: 10));
      opened.remove(nb);
      nb.dispose();
      final again = make();
      await again.load();
      await again.discoveryIdle;
      expect(again.binders, isEmpty);
      expect(Directory(made).listSync(), isEmpty, reason: 'nobody removes it after a restart');
      final next = await again.createBinder();
      expect(last(next.path), 'New binder 2');
      expect(Directory(made).listSync(), isEmpty);
    });
  });

  group('review follow-ups', () {
    String entryStem(File f) => last(f.path).split('.').first;

    test('B1a. a torn temporary of a recovery entry for another folder does not stop New binder', () async {
      final nb = make();
      await nb.load();
      final other = '${nb.defaultBinderFolderPath}${Platform.pathSeparator}Other';
      final e = await nb.recoveryStoreForTest!.write(folder: other, page: stray(), baseText: null, time: DateTime.now());
      final torn = File('${e.file.parent.path}/${last(e.file.path)}.1234567-1.tmp')..writeAsStringSync('{ torn');
      e.file.deleteSync();
      expect(entryStem(torn), isNot(contains('.')));
      final s = await nb.createBinder(name: 'Plain');
      expect(last(s.path), 'Plain');
      expect(torn.existsSync(), isTrue, reason: 'the torn file is left as it is');
    });

    test('B1b. a torn temporary that names the folder reserves it', () async {
      final nb = make();
      await nb.load();
      final absent = '${nb.defaultBinderFolderPath}${Platform.pathSeparator}Work';
      final e = await nb.recoveryStoreForTest!.write(folder: absent, page: stray(), baseText: null, time: DateTime.now());
      File('${e.file.parent.path}/${last(e.file.path)}.1234567-1.tmp').writeAsStringSync('{ torn');
      e.file.deleteSync();
      expect(last((await nb.createBinder(name: 'Work')).path), 'Work 2');
    });

    test('N1a. a binder file of another id put in place between the first write and the listing is refused', () async {
      final nb = make();
      await nb.load();
      final foreign = Binder.create(title: 'Foreign', color: binderPalette[0]);
      nb.binderHook = (point, path) async {
        if (point != 'recheck') return;
        File('$path/$binderFileName').writeAsStringSync(foreign.write());
      };
      await expectLater(
        nb.createBinder(),
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', allOf(contains('changed before it was listed'), contains('left in')))),
      );
      expect(nb.binders, isEmpty);
      expect(File('${binderRoot().path}/New binder/$binderFileName').readAsStringSync(), foreign.write());
    });

    test('N1b. a file dropped into a template folder after it was made refuses the first write and is left', () async {
      final nb = make();
      await nb.load();
      final t = await templateWithAsset(nb);
      late File dropped;
      nb.binderHook = (point, path) async {
        if (point != 'made') return;
        dropped = File('$path/note.txt')..writeAsStringSync('mine');
      };
      await expectLater(nb.createBinderFromTemplateInDefault(t), throwsA(isA<NotebookException>()));
      expect(dropped.readAsStringSync(), 'mine');
      expect(File('${dropped.parent.path}/$binderFileName').existsSync(), isFalse);
      expect(nb.binders, isEmpty);
    });

    test('N6. a busy folder when the new binder is listed says where the binder is left', () async {
      final nb = make();
      await nb.load();
      nb.binderHook = (point, path) async {
        if (point == 'recheck') throw StorageBusy(StorageBusyReason.coordination, [path]);
      };
      await expectLater(
        nb.createBinder(),
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', allOf(contains('busy'), contains('left in'), endsWith('Try again.')))),
      );
      expect(File('${binderRoot().path}/New binder/$binderFileName').existsSync(), isTrue, reason: 'the published binder file stays');
    });
  });

  group('Codex round 1', () {
    test('R-1. an entry left under a set-aside name that the sweep could not put back still reserves its name', () async {
      final nb = make();
      await nb.load();
      final rec = nb.recoveryStoreForTest!;
      final absent = '${nb.defaultBinderFolderPath}${Platform.pathSeparator}Work';
      final e = await rec.write(folder: absent, page: stray(), baseText: null, time: DateTime.now());
      final aside = File('${e.file.path}.1a2b3c.cas-old');
      e.file.renameSync(aside.path);
      // The sweep can't put it back: the file is held open (Windows) or the folder is read-only (elsewhere).
      RandomAccessFile? held;
      if (Platform.isWindows) {
        held = aside.openSync();
      } else {
        Process.runSync('chmod', ['555', rec.directory.path]);
      }
      try {
        final s = await nb.createBinder(name: 'Work');
        expect(last(s.path), 'Work 2');
        expect(aside.existsSync(), isTrue, reason: 'still under its aside name');
      } finally {
        held?.closeSync();
        if (!Platform.isWindows) Process.runSync('chmod', ['755', rec.directory.path]);
      }
      // Once the obstruction is gone the sweep puts it back, and the replay lands nothing in the new binder.
      await nb.recoverNowForTest();
      await nb.recoverNowForTest();
      expect(Directory(absent).existsSync(), isFalse);
      expect([for (final f in files(Directory('${nb.defaultBinderFolderPath}/Work 2'))) last(f.path)], [binderFileName]);
    });

    test('a kept conflict or recovered copy of an entry for another folder does not stop New binder; one for the folder reserves it', () async {
      final nb = make();
      await nb.load();
      final rec = nb.recoveryStoreForTest!;
      final sep = Platform.pathSeparator;
      final other = await rec.write(folder: '${nb.defaultBinderFolderPath}${sep}Other', page: stray(), baseText: null, time: DateTime.now());
      final work = await rec.write(folder: '${nb.defaultBinderFolderPath}${sep}Work', page: stray(), baseText: null, time: DateTime.now());
      String stem(File f) => last(f.path).split('.').first;
      other.file.renameSync('${rec.directory.path}$sep${stem(other.file)}-conflict-abcdef12.entry');
      work.file.renameSync('${rec.directory.path}$sep${stem(work.file)}-recovered-0badf00d.entry');
      expect(last((await nb.createBinder(name: 'Plain')).path), 'Plain');
      expect(last((await nb.createBinder(name: 'Work')).path), 'Work 2');
    });

    test('R-2. a binder file replaced after it was written: no page and no file is written beside the other binder', () async {
      final nb = make();
      await nb.load();
      final t = await templateWithAsset(nb);
      final foreign = Binder.create(title: 'Foreign', color: binderPalette[0]);
      late String made;
      nb.binderHook = (point, path) async {
        if (point != 'claimed') return;
        made = path;
        File('$path/$binderFileName').writeAsStringSync(foreign.write());
      };
      await expectLater(nb.createBinderFromTemplateInDefault(t), throwsA(isA<NotebookException>()));
      expect(File('$made/$binderFileName').readAsStringSync(), foreign.write(), reason: 'the other binder file is left');
      expect([for (final e in Directory(made).listSync()) last(e.path)], [binderFileName], reason: 'no page, no files');
      expect(nb.binders, isEmpty);
    });

    test('a binder file replaced after the last copy, before the listing: refused, the template\'s pages go, its files stay beside the other binder file (R-3)', () async {
      final nb = make();
      await nb.load();
      final t = await templateWithAsset(nb);
      final foreign = Binder.create(title: 'Foreign', color: binderPalette[0]);
      late String made;
      late String pageId;
      nb.binderHook = (point, path) async {
        if (point != 'recheck') return;
        made = path;
        pageId = _newPageId(path);
        File('$path/$binderFileName').writeAsStringSync(foreign.write());
      };
      await expectLater(nb.createBinderFromTemplateInDefault(t), throwsA(isA<NotebookException>()));
      expect(File('$made/$binderFileName').readAsStringSync(), foreign.write());
      expect(
        [for (final e in Directory(made).listSync()) last(e.path)]..sort(),
        ['$pageId.assets', binderFileName],
        reason: 'the page it wrote is gone; its files are kept, since the binder file is no longer the one written',
      );
      expect(File('$made/$pageId.assets/a.bin').readAsBytesSync(), [1, 2, 3]);
      expect(nb.binders, isEmpty);
    });

    test('R-3. a page renamed away before the rollback keeps its files: no attachment folder is removed while a page holds its id', () async {
      final nb = make();
      await nb.load();
      final t = await templateWithAsset(nb);
      late String made;
      late String pageId;
      nb.binderHook = (point, path) async {
        if (point != 'recheck') return;
        made = path;
        pageId = _newPageId(path);
        // Another writer keeps the page under another name (the binder file stays as
        // written), then the listing fails, so the rollback runs.
        File('$path/$pageId.canvas').renameSync('$path/kept.canvas');
        throw const FileSystemException('listing failed');
      };
      await expectLater(nb.createBinderFromTemplateInDefault(t), throwsA(anything));
      expect(File('$made/kept.canvas').existsSync(), isTrue, reason: 'never deleted: it is not the file written');
      expect(File('$made/$pageId.assets/a.bin').readAsBytesSync(), [1, 2, 3], reason: 'a surviving page holds the id, so its files stay');
      expect(nb.binders, isEmpty);
    });

    test('R-5. a folder swapped for a link to another empty folder is refused: nothing is written through the link', () async {
      final nb = make();
      await nb.load();
      final target = Directory('${root.path}/Target')..createSync();
      var linked = true;
      nb.binderHook = (point, path) async {
        if (point != 'made') return;
        Directory(path).deleteSync();
        try {
          Link(path).createSync(target.path);
        } on FileSystemException {
          linked = false; // no right to make a link on this machine
          Directory(path).createSync();
        }
      };
      Object? error;
      try {
        await nb.createBinder();
      } on Object catch (e) {
        error = e;
      }
      if (!linked) {
        markTestSkipped('links can not be made here');
        return;
      }
      expect(error, isA<NotebookException>());
      expect(target.listSync(), isEmpty, reason: 'nothing was written through the link');
      expect(nb.binders, isEmpty);
    });
  });

  // Run 2026-12-19-02, task 1: the claim API (run-diff-11 review).
  group('claims (run-diff-11)', () {
    test('R-4a. a folder being made into a binder is not made standalone, nor the default page folder', () async {
      final nb = make();
      await nb.load();
      final thrown = <String, Object?>{};
      nb.binderHook = (point, path) async {
        if (point != 'made') return;
        for (final (k, f) in [('add', nb.addStandaloneFolder), ('default', nb.setDefaultPageFolder)]) {
          try {
            await f(path);
          } on Object catch (e) {
            thrown[k] = e;
          }
        }
      };
      final s = await nb.createBinder();
      for (final k in ['add', 'default']) {
        expect(thrown[k], isA<NotebookException>().having((e) => e.message, 'message', contains('being made into a binder')), reason: k);
      }
      expect(nb.binders.map((b) => b.path), [s.path]);
      expect(nb.settings!.defaultPageFolder, isNull);
    });

    test('R-4b. a claim taken after the first check is refused right before the folder is recorded', () async {
      final nb = make();
      await nb.load();
      final dir = Directory('${root.path}/Loose')..createSync();
      // Runs up to its first await: the first check has passed.
      final adding = nb.addStandaloneFolder(dir.path);
      final claim = nb.binderZipClaim(dir.path);
      expect(claim, isNotNull);
      await expectLater(adding, throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains('being made into a binder'))));
      claim!.release();
      expect(last(await nb.addStandaloneFolder(dir.path)), 'Loose');
    });

    test('R-5. a claim is taken only when free and released only by its owner', () async {
      final nb = make();
      await nb.load();
      final path = '${nb.defaultBinderFolderPath}${Platform.pathSeparator}Shared';
      final first = nb.binderZipClaim(path)!;
      expect(nb.binderZipClaim(path.toUpperCase()), isNull, reason: 'a name differing in case is the same claim');
      expect(nb.claimFolderForPull(path), isNull);
      expect(nb.folderNameReservedNow(path), isTrue);
      expect(nb.folderNameReservedNow(path, owner: first.owner), isFalse, reason: 'not against its own owner');
      first.release();
      final pull = nb.claimFolderForPull(path)!;
      expect(pull.valid(), isTrue);
      first.release(); // a second release by the old owner drops nothing
      expect(pull.valid(), isTrue);
      expect(nb.binderZipClaim(path), isNull);
      pull.release();
      expect(pull.valid(), isFalse);
      expect(nb.binderZipClaim(path), isNotNull);
    });

    test('R-5b. a .zip open or a sync pull asking for the name New binder holds gets nothing, and New binder keeps its claim', () async {
      final nb = make();
      await nb.load();
      final seen = <String, Object?>{};
      nb.binderHook = (point, path) async {
        if (point != 'made') return;
        seen['zip'] = nb.binderZipClaim(path);
        seen['pull'] = nb.claimFolderForPull(path);
        seen['held'] = nb.folderNameReservedNow(path);
        try {
          await nb.addBinder(path);
        } on Object catch (e) {
          seen['add'] = e;
        }
      };
      final s = await nb.createBinder();
      expect(seen['zip'], isNull);
      expect(seen['pull'], isNull);
      expect(seen['held'], isTrue);
      expect(seen['add'], isA<NotebookException>(), reason: 'the failed claims did not drop New binder\'s');
      expect(nb.binders.map((b) => b.path), [s.path]);
      expect(nb.liveClaimsForTest, 0, reason: 'released once created');
    });

    test('V-1. a sync pull gets no claim on a reserved name: a listed binder or a recovery entry\'s folder', () async {
      final nb = make();
      await nb.load();
      final s = await nb.createBinder();
      expect(nb.claimFolderForPull(s.path), isNull, reason: 'a listed binder');
      final absent = '${nb.defaultBinderFolderPath}${Platform.pathSeparator}Work';
      await nb.recoveryStoreForTest!.write(folder: absent, page: stray(), baseText: null, time: DateTime.now());
      await nb.load();
      expect(nb.claimFolderForPull(absent), isNull, reason: 'a recovery entry\'s folder');
      expect(nb.liveClaimsForTest, 0, reason: 'nothing claimed');
      final free = nb.claimFolderForPull('${nb.defaultBinderFolderPath}${Platform.pathSeparator}Free');
      expect(free, isNotNull);
      free!.release();
    });

    test('listed rollback: a step failing after the new binder was listed keeps it, its pages and its files', () async {
      final nb = make();
      await nb.load();
      final t = await templateWithAsset(nb);
      late String made;
      nb.binderHook = (point, path) async {
        if (point != 'listed') return;
        made = path;
        throw const FileSystemException('a later step failed');
      };
      await expectLater(
        nb.createBinderFromTemplateInDefault(t),
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', startsWith('The binder was created, but a later step failed.'))),
      );
      final pageId = nb.binders.single.tree.roots.single.id;
      expect(nb.binders.single.path, made, reason: 'still listed');
      expect(File('$made/$binderFileName').existsSync(), isTrue);
      expect(File('$made/$pageId.canvas').existsSync(), isTrue);
      expect(File('$made/$pageId.assets/a.bin').readAsBytesSync(), [1, 2, 3]);
    });

    test('a file system with no folder identity: a plain empty folder is still used', () async {
      debugNoFolderIdentity = true;
      addTearDown(() => debugNoFolderIdentity = false);
      final nb = make();
      await nb.load();
      final s = await nb.createBinder();
      expect(last(s.path), 'New binder');
      expect(File('${s.path}/$binderFileName').existsSync(), isTrue);
      final t = await templateWithAsset(nb);
      final fromTemplate = await nb.createBinderFromTemplateInDefault(t);
      expect(File('${fromTemplate.path}/$binderFileName').existsSync(), isTrue);
    });
  });

  // Codex discovery 3 (D-6): a binder file replaced after the scan is caught
  // before the registration is committed, or by the reconcile after it.
  group('a binder file replaced after the scan (D-6)', () {
    for (final point in ['opened', 'listed']) {
      test('replaced at $point: the creation fails, nothing stays listed, the other binder\'s file is kept', () async {
        final nb = make();
        await nb.load();
        final theirs = Binder.create(title: 'Theirs', color: binderPalette.first).write();
        String? made;
        nb.binderHook = (p, path) async {
          if (p != point) return;
          made = path;
          File('$path/$binderFileName').writeAsStringSync(theirs);
        };
        await expectLater(nb.createBinder(), throwsA(isA<NotebookException>()));
        expect(made, isNotNull);
        expect(nb.binders, isEmpty);
        expect(binders.existsSync() ? binders.readAsStringSync() : '', isNot(contains('New binder')), reason: 'not in binders.json');
        expect(File('$made/$binderFileName').readAsStringSync(), theirs);
        final again = make();
        await again.load();
        expect(again.binders, isEmpty, reason: 'nothing listed after a restart');
      });
    }
  });

  // Codex discovery 3 (D-5): the made folder's identity is read inside the
  // coordinated creation, and the removal checks it inside its own grant.
  group('identity across the coordination (D-5)', () {
    late String real;
    late _Swapping coordinator;

    Future<Notebook> started() async {
      final nb = make();
      await nb.load();
      await binderRoot().create(recursive: true);
      real = binderRoot().resolveSymbolicLinksSync();
      coordinator = _Swapping(real);
      registerCoordinator(real, coordinator);
      addTearDown(() => unregisterCoordinator(real));
      return nb;
    }

    // Moves the new folder aside and puts an empty folder of the same name in its place.
    void swap(String path) {
      Directory(path).renameSync('$path.moved');
      Directory(path).createSync();
    }

    test('a folder swapped in after the make, before the coordinator returns, is not filled', () async {
      final nb = await started();
      final path = '${binderRoot().path}${Platform.pathSeparator}New binder';
      coordinator.afterBody = () {
        if (!Directory(path).existsSync() || Directory('$path.moved').existsSync()) return false;
        swap(path);
        return true;
      };
      await expectLater(nb.createBinder(), throwsA(isA<NotebookException>()));
      expect(File('$path/$binderFileName').existsSync(), isFalse, reason: 'nothing published into the swapped-in folder');
      expect(Directory(path).existsSync(), isTrue, reason: 'the swapped-in folder stays');
      expect(Directory('$path.moved').listSync(), isEmpty);
      expect(nb.binders, isEmpty);
    });

    test('a folder swapped in while the removal waits for its grant is not removed', () async {
      final nb = await started();
      String? made;
      nb.binderHook = (point, path) async {
        if (point != 'made') return;
        made = path;
        coordinator.beforeBody = () {
          swap(path);
          return true;
        };
        throw const FileSystemException('a later step failed');
      };
      await expectLater(nb.createBinder(), throwsA(isA<NotebookException>()));
      expect(coordinator.beforeBody, isNull, reason: 'the swap ran');
      expect(Directory(made!).existsSync(), isTrue, reason: 'the swapped-in empty folder is not removed');
      expect(Directory('$made.moved').existsSync(), isTrue);
    });
  });
}

// Runs every call; [beforeBody] and [afterBody] (once each, when they return
// true) run around the body of a call that writes in [root].
class _Swapping implements StorageCoordinator {
  _Swapping(this.root);

  final String root;
  bool Function()? beforeBody;
  bool Function()? afterBody;

  bool _inRoot(CoordinatedWrite write) =>
      write.intents.any((i) => i.kind == CoordinationKind.write && _same(i.path, root));

  static bool _same(String a, String b) {
    String n(String p) => p.replaceAll('\\', '/').replaceFirst(RegExp(r'/+$'), '').toLowerCase();
    return n(a) == n(b);
  }

  @override
  Future<T> coordinate<T>(CoordinatedWrite write, Future<T> Function() body) async {
    final inRoot = _inRoot(write);
    if (inRoot && (beforeBody?.call() ?? false)) beforeBody = null;
    final r = await body();
    if (inRoot && (afterBody?.call() ?? false)) afterBody = null;
    return r;
  }
}

// The id of the one page a template creation wrote in [folder].
String _newPageId(String folder) {
  final page = Directory(folder).listSync().whereType<File>().map((f) => f.path.split(RegExp(r'[\\/]')).last).singleWhere((n) => n.endsWith('.canvas'));
  return page.substring(0, page.length - '.canvas'.length);
}

// A recovery lock another process holds while [elsewhere] is true, as the lock
// reports it (two locks in one process don't conflict on POSIX).
class _HeldElsewhere extends RecoveryLock {
  _HeldElsewhere(super.file);

  bool elsewhere = true;

  @override
  bool check() => !elsewhere && super.check();

  @override
  RecoveryLockResult tryOnce() => elsewhere ? RecoveryLockResult.heldByOther : super.tryOnce();
}
