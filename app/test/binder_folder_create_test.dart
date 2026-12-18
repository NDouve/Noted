// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A test that hangs fails after 3 minutes instead of holding the run.
@Timeout(Duration(minutes: 5))
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/recovery_lock.dart';
import 'package:noted/src/recovery_store.dart';
import 'package:noted_core/noted_core.dart';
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

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_folder_create');
    pages = Directory('${root.path}/pages');
    binders = File('${root.path}/app/binders.json');
    settingsFile = File('${root.path}/app/settings.json');
    opened = [];
    openedSettings = [];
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

    test('6. an entry unreadable for the moment reserves its name by its file name; an undecodable name refuses', () async {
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
      // A damaged file whose name says nothing about its folder: no name is given.
      final junk = File('${nb.recoveryStoreForTest!.directory.path}/zzz.entry')..writeAsStringSync('{ not an entry');
      await expectLater(
        nb.createBinder(name: 'Other'),
        throwsA(isA<NotebookException>().having((x) => x.message, 'message', contains("kept-edits file can't be read"))),
      );
      expect(Directory('${nb.defaultBinderFolderPath}${Platform.pathSeparator}Other').existsSync(), isFalse);
      junk.deleteSync();
      expect(last((await nb.createBinder(name: 'Other')).path), 'Other');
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
      final lockFile = File('${root.path}/recovery.lock');
      final other = RecoveryLock(lockFile);
      expect(other.acquireSync(), RecoveryLockResult.acquired);
      final mine = RecoveryLock(lockFile);
      addTearDown(mine.releaseForTest);
      addTearDown(other.releaseForTest);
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
      other.releaseForTest();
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
}
