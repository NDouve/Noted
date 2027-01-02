// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A test that hangs fails after 5 minutes instead of holding the run.
@Timeout(Duration(minutes: 5))
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart' show buildModules;
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/open_files.dart' show openExistingFile;
import 'package:noted/src/recovery_lock.dart';
import 'package:noted/src/recovery_store.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_core/src/storage/exclusive_move.dart' show debugNoFolderIdentity;

import 'support/busy_retry.dart';
import 'support/notebook_folder.dart';
import 'support/real_io.dart';

// Every way a binder folder is made or taken, on a desktop: what recovery
// reserves, who holds a folder, and what a failed creation leaves.
void main() {
  late Directory root;
  late List<Notebook> opened;
  late List<AppSettings> openedSettings;
  String? pickAnswer;
  final sep = Platform.pathSeparator;

  setUp(() async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    root = await Directory.systemTemp.createTemp('noted_folder_claims');
    opened = [];
    openedSettings = [];
    pickAnswer = null;
  });

  tearDown(() async {
    for (final nb in opened) {
      nb.binderHook = null;
      await nb.discoveryIdle;
      await nb.flush();
      nb.dispose();
    }
    for (final s in openedSettings) {
      s.dispose();
    }
    debugDefaultTargetPlatformOverride = null;
    await deleteTestFolder(root);
  });

  Notebook make({RecoveryLock? lock}) {
    final s = AppSettings(File('${root.path}${sep}app${sep}settings.json'));
    openedSettings.add(s);
    final nb = Notebook(
      PageStore(Directory('${root.path}${sep}pages')),
      buildModules(),
      saveDelay: Duration.zero,
      bindersFile: File('${root.path}${sep}app${sep}binders.json'),
      settings: s,
      recoveryLock: lock,
      pickFolder: () async => pickAnswer,
      folderCheckInterval: Duration.zero,
    );
    opened.add(nb);
    return nb;
  }

  Future<void> close(Notebook nb) async {
    await nb.flush();
    nb.dispose();
    opened.remove(nb);
  }

  Directory binderRoot() => Directory('${root.path}/app/binders');
  File binders() => File('${root.path}/app/binders.json');

  String last(String p) => p.split(RegExp(r'[\\/]')).last;

  NotedPage stray() => NotedPage.create(PageMeta.create(id: 'eeeeeeeeeeeeeeee', title: 'Waits', order: 0));

  List<String> namesIn(String dir) => [for (final e in Directory(dir).listSync()) last(e.path)]..sort();

  // A binder template named [name] with one page.
  Future<NotedTemplate> template(Notebook nb, {String name = 'Work'}) async {
    final b = await nb.addBinder((Directory('${root.path}${sep}Src')..createSync()).path);
    await nb.createPage(binderPath: b.path);
    final t = await nb.saveBinderAsTemplate(b.path, name: name);
    await nb.removeBinder(b.path);
    return t;
  }

  group('what recovery reserves (DR R-3)', () {
    test('a binder from a template takes no folder name an entry may replay into, also after a restart', () async {
      final nb = make();
      await nb.load();
      final t = await template(nb);
      final absent = '${nb.defaultBinderFolderPath}${sep}Work';
      await nb.recoveryStoreForTest!.write(folder: absent, page: stray(), baseText: null, time: DateTime.now());
      final s = await nb.createBinderFromTemplateInDefault(t);
      await nb.flush();
      expect(namesIn(s.path), isNot(contains('eeeeeeeeeeeeeeee.canvas')), reason: 'the kept page of another binder does not land in the new one');
      final files = namesIn(s.path);
      await close(nb);
      final again = make();
      await again.load();
      await again.recoverNowForTest();
      expect(namesIn(s.path), files);
      expect(last(s.path), 'Work 2');
      expect(Directory(absent).existsSync(), isFalse);
    });

    test('New binder takes no folder name an entry may replay into, also after a restart', () async {
      final nb = make();
      await nb.load();
      final absent = '${nb.defaultBinderFolderPath}${sep}Work';
      await nb.recoveryStoreForTest!.write(folder: absent, page: stray(), baseText: null, time: DateTime.now());
      final s = await nb.createBinder(name: 'Work');
      await close(nb);
      final again = make();
      await again.load();
      await again.recoverNowForTest();
      expect(namesIn(s.path), [binderFileName], reason: 'the kept page of another binder does not land in the new one');
      expect(last(s.path), 'Work 2');
    });

    // A folder the user picks is not named by Noted, but its kept edits would land
    // in a new binder there all the same.
    for (final how in ['New binder in another folder…', 'a template']) {
      Future<BinderSection?> fill(Notebook nb, String path) async {
        if (how == 'a template') return nb.createBinderFromTemplate(await template(nb), path);
        pickAnswer = path;
        return nb.newBinderInFolder();
      }

      test('$how: a picked folder that recovery keeps an edit for takes no new binder, also after a restart', () async {
        final nb = make();
        await nb.load();
        final late = Directory('${root.path}${sep}Late');
        await nb.recoveryStoreForTest!.write(folder: late.path, page: stray(), baseText: null, time: DateTime.now());
        late.createSync();
        await expectLater(
          fill(nb, late.path),
          throwsA(isA<NotebookException>().having((e) => e.message, 'message', allOf(contains('keeps unsaved edits for that folder'), contains('Choose another folder')))),
        );
        await nb.recoverNowForTest();
        expect(late.listSync(), isEmpty);
        expect(nb.binders, isEmpty);
        expect(nb.claimsForTest, 0);
        expect(nb.recoveryStoreForTest!.indexEntries, hasLength(1), reason: 'the edit is still kept');
        final other = Directory('${root.path}${sep}Other')..createSync();
        expect((await fill(nb, other.path))!.available, isTrue);
        await close(nb);
        final again = make();
        await again.load();
        await again.recoverNowForTest();
        expect(late.listSync(), isEmpty);
        expect(again.binders.map((b) => last(b.path)), ['Other']);
      });

      test('$how: an edit kept for the folder right before the binder file is written stops it', () async {
        final nb = make();
        await nb.load();
        final rec = nb.recoveryStoreForTest!;
        final dir = Directory('${root.path}${sep}Late')..createSync();
        await rec.write(folder: dir.path, page: stray(), baseText: null, time: DateTime.now());
        final entry = rec.directory.listSync().whereType<File>().singleWhere((f) => f.path.endsWith('.entry'));
        final bytes = entry.readAsBytesSync();
        await rec.transaction((tx) async => entry.deleteSync());
        await rec.list();
        final coordinator = _Swapping(dir.path);
        registerCoordinator(coordinator.root, coordinator);
        addTearDown(() => unregisterCoordinator(coordinator.root));
        coordinator.beforeBody = () {
          if (dir.listSync().isEmpty) return false; // not yet: the temporary file is written first
          entry.writeAsBytesSync(bytes);
          return true;
        };
        await expectLater(fill(nb, dir.path), throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains('keeps unsaved edits for that folder'))));
        expect(coordinator.beforeBody, isNull, reason: 'the last moment was reached');
        expect(dir.listSync(), isEmpty);
        expect(nb.binders, isEmpty);
      });

      // As when a page is saved after its edits were kept: Noted marks the entry, then deletes it.
      for (final (what, changes) in [('lets go of an entry of another folder', 2), ('never stops changing', 1000)]) {
        test('$how: recovery $what while the binder is made', () async {
          final nb = make();
          await nb.load();
          final rec = nb.recoveryStoreForTest!;
          final t = how == 'a template' ? await template(nb) : null;
          final dir = Directory('${root.path}${sep}Late')..createSync();
          pickAnswer = dir.path;
          await rec.write(folder: '${root.path}${sep}Other', page: stray(), baseText: null, time: DateTime.now());
          final entry = rec.directory.listSync().whereType<File>().singleWhere((f) => f.path.endsWith('.entry'));
          var left = changes;
          final coordinator = _Swapping(dir.path);
          registerCoordinator(coordinator.root, coordinator);
          addTearDown(() => unregisterCoordinator(coordinator.root));
          coordinator.beforeBody = () {
            if (dir.listSync().isEmpty || left == 0) return false;
            left--;
            left == 0 ? entry.deleteSync() : entry.writeAsStringSync('${entry.readAsStringSync()} ');
            return false;
          };
          final made = t == null ? nb.newBinderInFolder() : nb.createBinderFromTemplate(t, dir.path);
          if (changes == 2) {
            expect((await made)!.available, isTrue);
            expect(left, 0, reason: 'set-up');
            expect(dir.listSync().map((f) => last(f.path)), contains(binderFileName));
          } else {
            await expectLater(made, throwsA(isA<NotebookException>().having((e) => e.message, 'message', startsWith("Kept edits can't be checked right now"))));
            expect(dir.listSync(), isEmpty);
            expect(nb.binders, isEmpty);
          }
          expect(nb.claimsForTest, 0);
        });
      }
    }

    test('a folder with a binder is opened with its own kept edits, which land in it', () async {
      final nb = make();
      await nb.load();
      final dir = Directory('${root.path}${sep}Mine')..createSync();
      File('${dir.path}$sep$binderFileName').writeAsStringSync(Binder.create(title: 'Mine', color: 'blue').write());
      await nb.recoveryStoreForTest!.write(folder: dir.path, page: stray(), baseText: null, time: DateTime.now());
      pickAnswer = dir.path;
      final s = (await nb.newBinderInFolder())!;
      expect(s.title, 'Mine');
      await nb.recoverNowForTest();
      expect(namesIn(dir.path), contains('eeeeeeeeeeeeeeee.canvas'));
    });

    test('what refuses for good says what to do: an entry of a newer Noted, one with no folder', () async {
      final nb = make();
      await nb.load();
      final store = nb.recoveryStoreForTest!;
      final e = await store.write(folder: '${root.path}${sep}Away', page: stray(), baseText: null, time: DateTime.now());
      final newer = e.file.readAsStringSync().replaceFirst('"format":2', '"format":3');
      for (final (text, said) in [(newer, 'Update Noted'), (null, 'Move that file to another folder to keep it')]) {
        if (text != null) {
          e.file.writeAsStringSync(text);
        } else {
          e.file.deleteSync();
          Directory(e.file.path).createSync(); // a folder under an entry's name
        }
        await expectLater(
          nb.createBinder(),
          throwsA(isA<NotebookException>().having((x) => x.message, 'message', allOf(contains(said), text == null ? contains(e.file.path) : isNot(contains('right now'))))),
        );
        expect(nb.binders, isEmpty);
      }
      Directory(e.file.path).deleteSync();
      expect((await nb.createBinder()).available, isTrue);
    });
  });

  // A binder template with one page and one file in that page's attachments.
  Future<NotedTemplate> templateWithAsset(Notebook nb, {String name = 'Tpl', String file = 'a.bin'}) async {
    final t = await template(nb, name: name);
    final assets = Directory('${root.path}/app/templates/${t.id}.assets/${t.pages.first.id}')..createSync(recursive: true);
    File('${assets.path}/$file').writeAsBytesSync([1, 2, 3]);
    return t;
  }

  group('creation is exclusive and never re-makes the folder', () {
    test('1. a name taken between the check and the make gives the next number', () async {
      final nb = make();
      await nb.load();
      final taken = Directory('${binderRoot().path}/New binder');
      nb.folderSeams.beforeCreate = (path) async {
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
      await expectLater(
        nb.createBinder(),
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', endsWith('use Open binder…'))),
      );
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

  group('without the recovery lock', () {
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
        throwsA(isA<NotebookException>().having((x) => x.message, 'message', startsWith('Noted is already open in another window'))),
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
      nb.folderSeams.budgetAnywhere = true;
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
      nb.folderSeams.list = (d) => Stream.fromIterable([
        for (var n = 1; n <= 999; n++) Directory('${d.path}/${n == 1 ? 'New binder' : 'New binder $n'}'),
      ]);
      await expectLater(
        nb.createBinder(),
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', allOf(contains('every name for its folder is taken'), endsWith('then try again.')))),
      );
      var calls = 0;
      nb.folderSeams.list = (d) {
        calls++;
        throw const FileSystemException('denied');
      };
      await expectLater(
        nb.createBinder(),
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', "Noted can't read the folder it would be in. Try again.")),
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
      nb.folderSeams.budgetAnywhere = true;
      var deep = binderRoot().path;
      Directory(deep).createSync(recursive: true);
      deep = '$deep/${'d' * (243 - deep.length - 1)}';
      Directory(deep).createSync(recursive: true);
      await nb.setDefaultBinderFolder(deep);
      await expectLater(
        nb.createBinder(name: '...'),
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains('folder path is too long'))),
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
        'bindersJson': norm(savedText(binders())),
        'recoveryEntries': nb.recoveryStoreForTest!.indexEntries.length,
      };
    }

    void resetDisk() {
      binderRoot().deleteSync(recursive: true);
      binders().deleteSync();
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

  group('what is in the new folder changes', () {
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
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', allOf(contains('changed before it was listed'), contains('left in'), endsWith('use Open binder…')))),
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

    test('R-2. a binder file replaced after it was written: no page and no file is written beside the other binder', () async {
      final nb = make();
      await nb.load();
      final t = await templateWithAsset(nb);
      final foreign = Binder.create(title: 'Foreign', color: binderPalette[0]);
      late String made;
      var pagesWritten = false;
      nb.binderHook = (point, path) async {
        if (point == 'pages-written') pagesWritten = true;
        if (point != 'claimed') return;
        made = path;
        File('$path/$binderFileName').writeAsStringSync(foreign.write());
      };
      await expectLater(nb.createBinderFromTemplateInDefault(t), throwsA(isA<NotebookException>()));
      expect(File('$made/$binderFileName').readAsStringSync(), foreign.write(), reason: 'the other binder file is left');
      expect([for (final e in Directory(made).listSync()) last(e.path)], [binderFileName], reason: 'no page, no files');
      expect(pagesWritten, isFalse, reason: 'refused before a page went in, not taken back after');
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

    test('a failed template with a subpage takes its files back: the subpage only names its parent', () async {
      final nb = make();
      await nb.load();
      final b = await nb.addBinder((Directory('${root.path}${sep}Src')..createSync()).path);
      final parent = await nb.createPage(binderPath: b.path);
      await nb.createPage(parentId: parent);
      final t = await nb.saveBinderAsTemplate(b.path, name: 'Tpl');
      await nb.removeBinder(b.path);
      File('${root.path}/app/templates/${t.id}.assets/${t.pages.first.id}/a.bin')
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync([1, 2, 3]);
      late String made;
      nb.binderHook = (point, path) async {
        if (point != 'recheck') return;
        made = path;
        expect(File('$path/${_pageIds(path).firstWhere((id) => Directory('$path/$id.assets').existsSync())}.assets/a.bin').existsSync(), isTrue);
        throw const FileSystemException('listing failed');
      };
      await expectLater(
        nb.createBinderFromTemplateInDefault(t),
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', isNot(contains('changed')))),
      );
      expect(Directory(made).existsSync(), isFalse, reason: 'nothing is left, so the folder goes too');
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

  group('claims', () {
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

    test('R-4b. a folder being made into a binder is refused for standalone pages, and one being taken for them gives no claim', () async {
      final nb = make();
      await nb.load();
      final names = await nb.folderNamesIn(root.path);
      final dir = Directory('${root.path}/Loose')..createSync(); // since the listing
      final claim = names.claim('Loose')!;
      await expectLater(
        nb.addStandaloneFolder(dir.path),
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains('being made into a binder'))),
      );
      claim.release();
      final adding = nb.addStandaloneFolder(dir.path); // up to its first await
      expect(names.claim('Loose'), isNull);
      expect(last(await adding), 'Loose');
      expect(names.claim('Loose'), isNull, reason: 'listed now');
      expect(nb.claimsForTest, 0);
    });

    test('a folder is not both opened as a binder and added for standalone pages', () async {
      final nb = make();
      await nb.load();
      final dir = Directory('${root.path}/Loose')..createSync();
      final adding = nb.addBinder(dir.path);
      await expectLater(nb.addStandaloneFolder(dir.path), throwsA(isA<NotebookException>()));
      await expectLater(nb.setDefaultPageFolder(dir.path), throwsA(isA<NotebookException>()));
      await expectLater(nb.setDefaultBinderFolder(dir.path), throwsA(isA<NotebookException>()));
      expect((await adding).available, isTrue);
      expect(nb.standaloneFolders, isEmpty);
      expect(nb.settings!.defaultBinderFolder, isNull);
    });

    test('nor while an edit waits for another binder', () async {
      final nb = make();
      await nb.load();
      final other = await nb.addBinder((Directory('${root.path}/Waits')..createSync()).path);
      await nb.recoveryStoreForTest!.write(folder: other.path, page: stray(), baseText: null, time: DateTime.now());
      final dir = Directory('${root.path}/Loose')..createSync();
      final adding = nb.addBinder(dir.path);
      await expectLater(nb.addStandaloneFolder(dir.path), throwsA(isA<NotebookException>()));
      expect((await adding).available, isTrue);
      expect(nb.standaloneFolders, isEmpty);
      final twice = Directory('${root.path}/Twice')..createSync();
      final both = await Future.wait([nb.addBinderChecked(twice.path), nb.addBinderChecked(twice.path)]);
      expect(both.map((r) => r.added), [true, false]);
      expect(nb.claimsForTest, 0);
    });

    test('two opens of one folder at once list it once', () async {
      final nb = make();
      await nb.load();
      final dir = Directory('${root.path}/Loose')..createSync();
      final both = await Future.wait([nb.addBinderChecked(dir.path), nb.addBinderChecked(dir.path)]);
      expect(both.map((r) => r.added), [true, false]);
      expect(both.first.section, same(both.last.section));
      final pages = Directory('${root.path}/Pages2')..createSync();
      expect(await Future.wait([nb.addStandaloneFolder(pages.path), nb.addStandaloneFolder(pages.path)]), hasLength(2));
      expect(nb.standaloneFolders, hasLength(1));
      expect(nb.claimsForTest, 0);
    });

    test('R-5. a claim is taken only when free and let go only by its owner', () async {
      final nb = make();
      await nb.load();
      final names = await nb.folderNamesIn(root.path);
      final first = names.claim('Shared')!;
      expect(first.valid(), isTrue);
      expect(names.claim('SHARED'), isNull, reason: 'a name differing in case is the same claim');
      first.release();
      expect(first.valid(), isFalse);
      final second = names.claim('Shared')!;
      first.release(); // a second release by the old owner drops nothing
      expect(second.valid(), isTrue);
      expect(names.claim('Shared'), isNull);
      second.release();
      expect(nb.claimsForTest, 0);
    });

    test('a claim on a new name is no longer valid once recovery changed', () async {
      final nb = make();
      await nb.load();
      final claim = (await nb.folderNamesIn(root.path)).claim('Work')!;
      expect(claim.valid(), isTrue);
      await nb.recoveryStoreForTest!.write(folder: '${root.path}${sep}Work', page: stray(), baseText: null, time: DateTime.now());
      expect(claim.valid(), isFalse);
      expect(claim.problem()!.message, startsWith("Kept edits can't be checked"));
      claim.release();
      expect((await nb.folderNamesIn(root.path)).claim('Work'), isNull);
    });

    test('V-1. a sync pull gets no claim on a reserved name: a listed binder, a recovery entry\'s folder, or a folder being made', () async {
      final nb = make();
      await nb.load();
      Object? during = 'not asked';
      nb.binderHook = (point, path) async {
        if (point == 'made') during = await nb.claimFolderForPull(path);
      };
      final s = await nb.createBinder();
      nb.binderHook = null;
      expect(during, isNull, reason: 'being made');
      expect(await nb.claimFolderForPull(s.path), isNull, reason: 'a listed binder');
      final absent = '${nb.defaultBinderFolderPath}${sep}Work';
      await nb.recoveryStoreForTest!.write(folder: absent, page: stray(), baseText: null, time: DateTime.now());
      expect(await nb.claimFolderForPull(absent), isNull, reason: 'a recovery entry\'s folder');
      expect(nb.claimsForTest, 0);
    });

    test('a pull\'s claim: before the folder is there any recovery write ends it; after that only an edit kept for the folder', () async {
      final nb = make();
      await nb.load();
      final path = '${nb.defaultBinderFolderPath}${sep}Pulled';
      Future<void> keep(String folder, String id) => nb.recoveryStoreForTest!.write(
        folder: folder,
        page: NotedPage.create(PageMeta.create(id: id, title: 'Waits', order: 0)),
        baseText: null,
        time: DateTime.now(),
      );
      final early = (await nb.claimFolderForPull(path))!;
      expect(early.valid(), isTrue);
      await keep(nb.defaultFolderPath, 'aaaaaaaaaaaaaaa1');
      expect(early.valid(), isFalse, reason: 'what is kept changed before the make');
      early.release();
      final claim = (await nb.claimFolderForPull(path))!;
      Directory(path).createSync(recursive: true);
      await keep(nb.defaultFolderPath, 'aaaaaaaaaaaaaaa2');
      expect(claim.valid(), isTrue, reason: 'an edit kept elsewhere does not stop the round');
      await nb.discoverBinders();
      await expectLater(nb.addBinder(path), throwsA(isA<NotebookException>()), reason: 'the pull holds it');
      await keep(path, 'aaaaaaaaaaaaaaa3');
      expect(claim.valid(), isFalse, reason: 'an edit kept for this folder');
      claim.release();
      expect(nb.claimsForTest, 0);
    });

    test('a pull may take a folder in a pull-only root, where New binder may not', () async {
      final top = Directory('${root.path}/wc')..createSync();
      final nb = Notebook(
        PageStore(Directory('${root.path}/pages')),
        buildModules(),
        saveDelay: Duration.zero,
        bindersFile: binders(),
        settings: AppSettings(File('${root.path}/app/settings.json'))..defaultBinderFolder = top.path,
        readOnlyRoots: [top.path],
        folderCheckInterval: Duration.zero,
      );
      addTearDown(nb.dispose);
      await nb.load();
      await expectLater(nb.createBinder(), throwsA(isA<NotebookException>()));
      final claim = (await nb.claimFolderForPull('${top.path}${sep}Theirs'))!;
      expect(claim.valid(), isTrue);
      claim.release();
      expect(claim.valid(), isFalse);
    });

    group('a pull and a binder of its own that is still listed', () {
      late Directory top;
      late Notebook nb;
      const oldId = 'aaaaaaaaaaaaaaaa', newId = 'bbbbbbbbbbbbbbbb';
      String at(String name) => '${top.path}$sep$name';
      void arrive(String name, String id) {
        final d = Directory(at(name))..createSync();
        File('${d.path}$sep$binderFileName').writeAsStringSync(Binder.create(id: id, title: '$name $id', color: 'blue').write());
      }

      setUp(() async {
        top = Directory('${root.path}${sep}wc')..createSync();
        nb = Notebook(
          PageStore(Directory('${root.path}${sep}pages')),
          buildModules(),
          saveDelay: Duration.zero,
          bindersFile: binders(),
          readOnlyRoots: [top.path],
          folderCheckInterval: Duration.zero,
        );
        addTearDown(nb.dispose);
        await nb.load();
        arrive('Work', oldId);
        await nb.addBinder(at('Work'));
      });

      for (final id in [newId, oldId]) {
        test('its folder is gone: the name is the pull\'s again, for ${id == newId ? 'another binder, which takes nothing of the old one over' : 'the same binder'}', () async {
          expect(await nb.claimFolderForPull(at('Work')), isNull, reason: 'its folder is there');
          Directory(at('Work')).deleteSync(recursive: true);
          await nb.checkFolders();
          expect(nb.binders.single.missing, isTrue);
          final claim = (await nb.claimFolderForPull(at('Work')))!;
          expect(claim.valid(), isTrue);
          arrive('Work', id);
          expect(claim.valid(), isTrue);
          claim.release();
          await nb.checkFolders();
          final b = nb.binders.single;
          expect((b.path, b.missing, nb.binderKeyOf(b.path)), (at('Work'), false, oldId));
          if (id == oldId) {
            expect((b.available, b.other), (true, null));
            return;
          }
          expect((b.binder, b.other!.id), (null, newId), reason: 'as for any folder that holds another binder');
          await nb.useThisBinder(b.path);
          expect((nb.binders.single.binder!.id, nb.binderKeyOf(b.path)), (newId, newId));
        });
      }

      test('the name stays taken: a folder is there again, an edit is kept for it, or a new binder asks', () async {
        Directory(at('Work')).deleteSync(recursive: true);
        await nb.checkFolders();
        expect((await nb.folderNamesIn(top.path)).claim('Work'), isNull, reason: 'only a pull gets it');
        Directory(at('Work')).createSync();
        expect(await nb.claimFolderForPull(at('Work')), isNull);
        Directory(at('Work')).deleteSync();
        await nb.recoveryStoreForTest!.write(folder: at('Work'), page: stray(), baseText: null, time: DateTime.now());
        expect(await nb.claimFolderForPull(at('Work')), isNull);
        expect(nb.claimsForTest, 0);
      });

      test('a missing binder that no pull made keeps its name', () async {
        final mine = (Directory('${root.path}${sep}Mine')..createSync()).path;
        await nb.addBinder(mine);
        Directory(mine).deleteSync(recursive: true);
        await nb.checkFolders();
        expect(nb.binders.last.missing, isTrue);
        expect(await nb.claimFolderForPull(mine), isNull);
      });
    });

    test('Open binder… and opening a binder file make no binder when the file goes after it was seen', () async {
      final nb = make();
      await nb.load();
      final dir = Directory('${root.path}/Gone')..createSync();
      final f = File('${dir.path}$sep$binderFileName')..writeAsStringSync(Binder.create(title: 'Gone', color: 'blue').write());
      nb.binderHook = (point, path) async {
        if (point == 'recheck' && f.existsSync()) f.deleteSync();
      };
      pickAnswer = dir.path;
      await expectLater(nb.openBinder(), throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains('has no binder'))));
      expect(dir.listSync(), isEmpty);
      f.writeAsStringSync(Binder.create(title: 'Gone', color: 'blue').write());
      await expectLater(openExistingFile(nb, f.path), throwsA(anything));
      expect(dir.listSync(), isEmpty);
      expect(nb.binders, isEmpty);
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
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', allOf(startsWith('The binder was created and is in the sidebar, but a later step failed'), endsWith('start Noted again.')))),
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
    test('one of its pages is already open when another binder takes the folder: it stays listed and held, and what was typed lands when its file is back', () async {
      final nb = make();
      await nb.load();
      final t = await template(nb);
      late String page, box, original;
      late File file;
      nb.binderHook = (point, path) async {
        if (point != 'listed') return;
        nb.binderHook = null;
        file = File('$path$sep$binderFileName');
        original = file.readAsStringSync();
        page = namesIn(path).firstWhere((n) => n.endsWith('.canvas')).split('.').first;
        await nb.open(page);
        box = nb.current!.createBoxAt(const Bounds(10, 10, 0, 0)).id;
        file.writeAsStringSync(Binder.create(title: 'Theirs', color: 'blue').write());
      };
      final s = await nb.createBinderFromTemplateInDefault(t);
      expect(s.available, isFalse);
      expect(nb.binders.map((b) => b.path), [s.path]);
      expect(nb.isReadOnlyPage(page), isTrue);
      expect(nb.recoveryStoreForTest!.indexEntries.where((e) => e.pageId == page).single.page.node(box), isNotNull);
      file.writeAsStringSync(original);
      await nb.checkBinderFile(file.path);
      await nb.flush();
      final landed = File('${s.path}$sep$page.canvas');
      await realIoUntil(() {
        final text = readNow(landed.readAsStringSync);
        return text != null && readPage(text).node(box) != null;
      }, 'the kept edits to land');
    });

    test('damaged right after it was listed: the creation fails, and nothing stays listed', () async {
      final nb = make();
      await nb.load();
      File? file;
      nb.binderHook = (point, path) async {
        if (point == 'listed') (file = File('$path$sep$binderFileName')).writeAsStringSync('{ damaged');
      };
      await expectLater(nb.createBinder(), throwsA(isA<NotebookException>()));
      expect(nb.binders, isEmpty);
      expect(file!.readAsStringSync(), '{ damaged');
    });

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
        expect(readNow(binders().readAsStringSync) ?? '', isNot(contains('New binder')), reason: 'not in binders.json');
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
    late _Swapping coordinator;

    Future<Notebook> started() async {
      final nb = make();
      await nb.load();
      await binderRoot().create(recursive: true);
      coordinator = _Swapping(binderRoot().path);
      registerCoordinator(coordinator.root, coordinator);
      addTearDown(() => unregisterCoordinator(coordinator.root));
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
// true) run around the body of a call that writes in [root], written as the notebook
// does: the resolved path of a Windows temp folder is another one (RUNNER~1).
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

// The ids of the page files in [folder].
List<String> _pageIds(String folder) => [
  for (final f in Directory(folder).listSync().whereType<File>())
    if (f.path.endsWith('.canvas')) f.path.split(RegExp(r'[\\/]')).last.replaceFirst('.canvas', ''),
];
