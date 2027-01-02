// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A test that hangs fails after 5 minutes instead of holding the run.
@Timeout(Duration(minutes: 5))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart' show buildModules;
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/device_storage.dart' show initDeviceStorage, resetDeviceStorage;
import 'package:noted/src/notebook.dart';
import 'package:noted/src/recovery_lock.dart';
import 'package:noted/src/recovery_store.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_core/src/storage/dataless.dart' show debugMarkDataless, debugUnmarkDataless;

import 'support/notebook_folder.dart';
import 'support/real_io.dart';
import 'support/same_path.dart';
import 'support/user_move.dart';

/// Releases the root at the call that makes [folder]: before its body, or once
/// the folder is there. The make names only the folder it goes into.
class _ReleaseAtMake implements StorageCoordinator {
  _ReleaseAtMake(this.release, this.folder, {required this.before});

  final void Function() release;
  final Directory folder;
  final bool before;

  @override
  Future<T> coordinate<T>(CoordinatedWrite write, Future<T> Function() body) async {
    final makes = !folder.existsSync() && write.intents.any((i) => i.path.endsWith('binders'));
    if (makes && before) release();
    final r = await body();
    if (makes && !before) release();
    return r;
  }
}

// New binder takes no name a
// recovery entry may replay into, and refuses while a recovery file can't be
// read (verification-3 R-1 and R-6, D-8): on a phone here, on a desktop at the end
// and in binder_folder_claims_test.dart.
void main() {
  late Directory root;
  final opened = <Notebook>[];
  final settings = <AppSettings>[];
  final sep = Platform.pathSeparator;
  const pageId = 'eeeeeeeeeeeeeeee';

  Directory docs(String c) => Directory('${root.path}$sep$c${sep}Documents');
  String support(String c) => '${root.path}$sep$c${sep}Support';
  String recDir(String c) => '${support(c)}${sep}Noted${sep}recovery';
  String last(String p) => p.split(RegExp(r'[\\/]')).last;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_folder_create');
  });

  tearDown(() async {
    for (final nb in opened) {
      nb.dispose();
    }
    opened.clear();
    for (final s in settings) {
      s.dispose();
    }
    settings.clear();
    storedReadObserver = null;
    debugDefaultTargetPlatformOverride = null;
    resetDeviceStorage();
    debugResetCoordination();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    await deleteTestFolder(root);
  });

  // An app container [c] on a phone.
  Future<void> container(String c) async {
    resetDeviceStorage();
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final d = docs(c)..createSync(recursive: true);
    final s = Directory(support(c))..createSync(recursive: true);
    await initDeviceStorage(documents: () async => d, cache: () async => s, support: () async => s);
  }

  Notebook build(String c, {RecoveryLock? lock}) {
    final d = docs(c).path;
    final s = AppSettings(File('${support(c)}${sep}Noted${sep}settings.json'));
    settings.add(s);
    final nb = Notebook(
      PageStore(Directory('$d${sep}Noted${sep}pages')..createSync(recursive: true)),
      buildModules(),
      saveDelay: Duration.zero,
      bindersFile: File('$d${sep}Noted${sep}binders.json'),
      recoveryDirectory: Directory(recDir(c)),
      settings: s,
      recoveryLock: lock,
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

  NotedPage stray() => NotedPage.create(PageMeta.create(id: pageId, title: 'Waits', order: 0));

  String inBinders(Notebook nb, String name) => '${nb.defaultBinderFolderPath}$sep$name';

  // An entry for [folder]; with [asOldApp], as the build before relative paths
  // wrote it (an absolute path, named by it).
  Future<File> keep(Notebook nb, String folder, {bool asOldApp = false}) async {
    if (asOldApp) debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      final e = await nb.recoveryStoreForTest!.write(folder: folder, page: stray(), baseText: null, time: DateTime.now(), freshSlot: true);
      return e.file;
    } finally {
      if (asOldApp) debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    }
  }

  // An old app container's folder [name] in the default binder folder: it
  // resolves to the same folder in this container.
  String oldContainer(String name) => '${root.path}${sep}OLD${sep}Documents${sep}Noted${sep}binders$sep$name';

  // An entry for the folder [name] in container [c]'s default binder folder,
  // written by a store of its own before any notebook runs.
  Future<File> keepFirst(String c, String name) async {
    final folder = '${docs(c).path}${sep}Noted${sep}binders$sep$name';
    final e = await RecoveryStore(Directory(recDir(c))).write(folder: folder, page: stray(), baseText: null, time: DateTime.now());
    return e.file;
  }

  String stemOf(File f) => last(f.path).split('.').first;

  List<String> files(Directory d) => [
    for (final e in d.listSync(followLinks: false))
      if (e is File) last(e.path),
  ];

  // Every name and the bytes of every file under [dir].
  Map<String, String> snapshot(String dir) => {
    for (final e in Directory(dir).listSync(recursive: true, followLinks: false))
      e.path: e is File ? contentHash(e.readAsBytesSync()) : '${e.runtimeType}',
  };

  // Makes [f] unreadable until the returned call (a mandatory lock: Windows).
  void Function() hold(File f) {
    final raf = f.openSync(mode: FileMode.append)..lockSync(FileLock.exclusive);
    return () {
      raf.unlockSync();
      raf.closeSync();
    };
  }

  Matcher refusedWith(String text) => throwsA(isA<NotebookException>().having((x) => x.message, 'message', startsWith(text)));
  final refusal = refusedWith("Kept edits can't be checked right now. Try again.");
  final elsewhere = refusedWith('Noted is already open in another window');
  final updateNoted = refusedWith('Some kept edits are from a newer version of Noted. Update Noted');
  final noFolder = refusedWith("Noted can't tell which folder some kept edits are for. Restart Noted");

  const lockOnly = 'needs a mandatory file lock (Windows)';

  group('verification-3 R-1: an unfinished write of an old app container', () {
    test('it can\'t be read: New binder is refused; once it reads it reserves the name, and replay and a restart put nothing in the new binder', () async {
      await container('c1');
      final work1 = '${docs('c1').path}${sep}Noted${sep}binders${sep}Work';
      // The first write for the absent Work stops after its temporary is complete.
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      final stopped = RecoveryStore(
        Directory(recDir('c1')),
        hook: (p) async {
          if (p == 'tmp-written') throw const FileSystemException('stopped');
        },
      );
      await expectLater(
        stopped.write(folder: work1, page: stray(), baseText: null, time: DateTime.now()),
        throwsA(isA<FileSystemException>()),
      );
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final tmpName = last(Directory(recDir('c1')).listSync().whereType<File>().single.path);
      expect(tmpName, matches(RegExp(r'\.entry\.\d+-\d+\.tmp$')));
      // The app container changes.
      await userMove(docs('c1').parent, docs('c2').parent.path);
      await container('c2');
      final tmp = File('${recDir('c2')}$sep$tmpName');
      final release = hold(tmp);
      var nb = build('c2');
      try {
        await nb.load();
        await expectLater(nb.createBinder(name: 'Work'), refusal);
        expect(Directory(inBinders(nb, 'Work')).existsSync(), isFalse, reason: 'no folder made');
      } finally {
        release();
      }
      final s = await nb.createBinder(name: 'Work');
      expect(last(s.path), 'Work 2');
      await nb.recoverNowForTest();
      await nb.recoverNowForTest();
      await close(nb);
      nb = build('c2');
      await nb.load();
      await nb.recoverNowForTest();
      expect(Directory(inBinders(nb, 'Work')).existsSync(), isFalse, reason: 'nothing replays into the absent folder');
      expect(files(Directory(s.path)), [binderFileName], reason: 'nothing landed in the new binder');
      final kept = await nb.recoveryStoreForTest!.list();
      expect(kept.entries.where((e) => e.pageId == pageId), hasLength(1), reason: 'the generation is still kept');
    }, skip: Platform.isWindows ? null : lockOnly);
  });

  group('the recovery rule on mobile', () {
    test('5. an entry kept under an absent folder reserves it, and a restart replays nothing into the new binder', () async {
      await container('c');
      var nb = build('c');
      await nb.load();
      final absent = inBinders(nb, 'Work');
      await keep(nb, absent);
      final s = await nb.createBinder(name: 'Work');
      expect(last(s.path), 'Work 2');
      expect(Directory(absent).existsSync(), isFalse);
      await close(nb);
      nb = build('c');
      await nb.load();
      await nb.recoverNowForTest();
      expect(Directory(absent).existsSync(), isFalse, reason: 'nothing replays into the absent folder');
      expect(files(Directory(s.path)), [binderFileName]);
    });

    test('the root released before or after the folder is made: busy, nothing is written, and the retry goes on', () async {
      await container('c');
      final nb = build('c');
      await nb.load();
      final real = root.resolveSymbolicLinksSync();
      for (final (name, before) in [('Early', true), ('Late', false)]) {
        final folder = Directory(inBinders(nb, name));
        registerCoordinator(
          real,
          _ReleaseAtMake(() => unregisterCoordinator(real), folder, before: before),
        );
        await expectLater(
          nb.createBinder(name: name),
          throwsA(
            isA<NotebookException>().having((x) => x.message, 'message', 'Could not create the binder: the folder is busy. Try again.'),
          ),
        );
        expect(folder.existsSync(), !before, reason: name);
        if (!before) expect(folder.listSync(), isEmpty, reason: 'written with no coordination');
        expect(nb.binders, isEmpty);
      }
      expect(last((await nb.createBinder(name: 'Early')).path), 'Early');
    });

    // D-8, each kind on its own: a file that can't be read now may be an old
    // app container's entry for any folder.
    final kinds = <String, String Function(String stem)>{
      'an entry': (s) => '$s.entry',
      'an aside (.cas-old)': (s) => '$s.entry.12-ab-cd.cas-old',
      'a kept conflict copy': (s) => '$s-conflict-abcdef12.entry',
    };
    for (final k in kinds.entries) {
      for (final how in ['held (a read error)', 'not downloaded']) {
        test('${k.key}, $how: New binder is refused and the file left; once it reads, the retry goes on', () async {
          await container('c');
          final nb = build('c');
          await nb.load();
          final e = await keep(nb, oldContainer('Other'), asOldApp: true);
          final f = File('${e.parent.path}$sep${k.value(stemOf(e))}');
          await userMove(e, f.path);
          final bytes = f.readAsBytesSync();
          final void Function() restore;
          if (how.startsWith('held')) {
            restore = hold(f);
          } else {
            debugMarkDataless(f.path);
            restore = () => debugUnmarkDataless(f.path);
          }
          try {
            await expectLater(nb.createBinder(name: 'Other'), refusal);
            expect(Directory(inBinders(nb, 'Other')).existsSync(), isFalse, reason: 'no folder made');
          } finally {
            restore();
          }
          expect(f.readAsBytesSync(), bytes, reason: 'left as it is');
          expect(last((await nb.createBinder(name: 'Other')).path), 'Other 2', reason: 'it reads now, and reserves its folder');
        }, skip: how.startsWith('held') && !Platform.isWindows ? lockOnly : null);
      }
    }

    test('R-6. an entry and an aside holding invalid UTF-8 are malformed: New binder goes on, every time, and both are left', () async {
      await container('c');
      // Written before this notebook runs: it knows the entry only from its file.
      final e = await keepFirst('c', 'Work');
      final aside = File('${e.path}.12-ab-cd.cas-old');
      final bad = [...e.readAsBytesSync().take(20), 0xff, 0xfe];
      e.writeAsBytesSync(bad);
      final nb = build('c');
      await nb.load();
      // After load, which puts a killed write's aside back.
      aside.writeAsBytesSync(bad);
      final before = snapshot(recDir('c'));
      expect(before.keys, containsAll([e.path, aside.path]));
      Map<String, String>? atMake;
      nb.binderHook = (point, path) async {
        if (point == 'recheck') atMake ??= snapshot(recDir('c'));
      };
      expect(last((await nb.createBinder(name: 'Work')).path), 'Work', reason: 'they reserve nothing');
      expect(atMake, before, reason: 'left as they are');
      expect(atMake!.keys, containsAll([e.path, aside.path]), reason: 'both there right before creation');
      expect(last((await nb.createBinder(name: 'Plain')).path), 'Plain', reason: 'and refuse nothing later');
    });

    test('an entry this notebook holds in its index reserves its folder, even when its file stops reading as one', () async {
      await container('c');
      final nb = build('c');
      await nb.load();
      final e = await keep(nb, inBinders(nb, 'Work'));
      e.writeAsStringSync('{ not an entry');
      expect(last((await nb.createBinder(name: 'Work')).path), 'Work 2');
    });

    test('malformed content is ignored: New binder goes on and the file is left', () async {
      await container('c');
      final nb = build('c');
      await nb.load();
      final e = await keep(nb, oldContainer('Other'), asOldApp: true);
      e.writeAsStringSync('{ not an entry');
      expect(last((await nb.createBinder(name: 'Other')).path), 'Other');
      expect(e.readAsStringSync(), '{ not an entry');
    });

    test('7a. a failed listing of the replay is not what creation relies on: its own inspection reserves the entry', () async {
      await container('c');
      final nb = build('c');
      await nb.load();
      // Written by a store of its own: this notebook's index doesn't hold it.
      await RecoveryStore(Directory(recDir('c'))).write(folder: inBinders(nb, 'Work'), page: stray(), baseText: null, time: DateTime.now());
      var fail = true;
      nb.recoveryStoreForTest!.hook = (point) async {
        if (point == 'list' && fail) {
          fail = false;
          throw const FileSystemException('read failed');
        }
      };
      await nb.recoverNowForTest(); // the replay's listing throws
      expect(fail, isFalse);
      expect(nb.recoveryStoreForTest!.indexEntries, isEmpty, reason: 'only the inspection can find it');
      expect(last((await nb.createBinder(name: 'Work')).path), 'Work 2');
    });

    test('7b. with the recovery lock unavailable New binder is refused; with it back, the next number', () async {
      await container('c');
      // Held by another process, as the lock reports it.
      final lock = _HeldElsewhere(File('${root.path}${sep}recovery.lock'));
      addTearDown(lock.releaseForTest);
      final nb = build('c', lock: lock);
      await nb.load();
      final absent = inBinders(nb, 'Work');
      await RecoveryStore(Directory(recDir('c'))).write(folder: absent, page: stray(), baseText: null, time: DateTime.now());
      await expectLater(nb.createBinder(name: 'Work'), elsewhere);
      expect(Directory(absent).existsSync(), isFalse);
      expect(nb.binders, isEmpty);
      lock.elsewhere = false;
      expect(last((await nb.createBinder(name: 'Work')).path), 'Work 2');
    });

    test('V-3. an entry whose Documents-form folder can\'t be resolved refuses New binder; once discarded, New binder makes the folder', () async {
      await container('c');
      final nb = build('c');
      await nb.load();
      // An `@documents/` folder with `..` resolves to nothing (lower case, so
      // the name is the same whether or not the store folds case).
      const bad = '@documents/../work';
      final e = await RecoveryStore(Directory(recDir('c'))).write(folder: inBinders(nb, 'Other'), page: stray(), baseText: null, time: DateTime.now());
      final j = jsonDecode(e.file.readAsStringSync()) as Map<String, dynamic>..['folder'] = bad;
      final f = File('${recDir('c')}$sep${_legacyName(bad, pageId)}.entry')..writeAsStringSync(jsonEncode(j));
      await userDelete(e.file);
      await expectLater(nb.createBinder(name: 'Work'), noFolder);
      expect(Directory(inBinders(nb, 'Work')).existsSync(), isFalse);
      // Discarded as "Discard kept changes" does it: deleted in a recovery
      // transaction.
      final rec = nb.recoveryStoreForTest!;
      final kept = (await rec.list()).entries.where((x) => x.pageId == pageId).single;
      await rec.transaction((tx) => tx.delete(kept));
      expect(f.existsSync(), isFalse);
      final s = await nb.createBinder(name: 'Work');
      expect(last(s.path), 'Work');
      expect(files(Directory(s.path)), [binderFileName]);
    });

    // D-2: reservation, migration and listing name a file the same way, so one
    // with an extra dotted part is foreign to all three, and left (0124).
    Future<void> dottedIsForeign(Future<List<File>> Function(Notebook nb) place) async {
      await container('c');
      var nb = build('c');
      await nb.load();
      // After load, unknown to this notebook's index.
      final placed = await place(nb);
      final bytes = [for (final f in placed) f.readAsBytesSync()];
      final s = await nb.createBinder(name: 'Work');
      expect(last(s.path), 'Work', reason: 'it reserves nothing');
      await nb.recoverNowForTest();
      await close(nb);
      nb = build('c');
      await nb.load();
      await nb.recoverNowForTest();
      expect(files(Directory(s.path)), [binderFileName], reason: 'replay put nothing in the new binder');
      expect([for (final f in placed) f.readAsBytesSync()], bytes, reason: 'left as they are');
    }

    test('D-2. a dotted entry (<stem>.backup.entry) reserves nothing, replays nothing and is left', () async {
      await dottedIsForeign((nb) async {
        final e = await RecoveryStore(Directory(recDir('c')))
            .write(folder: inBinders(nb, 'Work'), page: stray(), baseText: null, time: DateTime.now());
        final to = File(e.file.path.replaceFirst(RegExp(r'\.entry$'), '.backup.entry'));
        await userMove(e.file, to.path);
        return [to];
      });
    });

    // D-4: a page or base of a newer format can't be read here, so where its
    // entry goes can't be known: New binder is refused, for any name.
    String newer(String page) {
      final n = page.replaceFirst(RegExp(r'"format"\s*:\s*1'), '"format":99');
      expect(n, isNot(page));
      return n;
    }

    Future<void> newerRefuses(Future<List<File>> Function(Notebook nb) place) async {
      await container('c');
      final nb = build('c');
      await nb.load();
      final placed = await place(nb);
      final before = snapshot(recDir('c'));
      expect(before.keys, containsAll([for (final f in placed) f.path]));
      await expectLater(nb.createBinder(name: 'Other'), updateNoted);
      expect(Directory(inBinders(nb, 'Other')).existsSync(), isFalse);
      expect(nb.binders, isEmpty);
      expect(snapshot(recDir('c')), before, reason: 'left as they are');
    }

    // An entry for Work whose [field] (page or base) is of a newer format.
    Future<List<File>> newerIn(Notebook nb, String field) async {
      final e = await RecoveryStore(Directory(recDir('c'))).write(
        folder: inBinders(nb, 'Work'),
        page: stray(),
        baseText: field == 'base' ? writePage(stray()) : null,
        time: DateTime.now(),
      );
      final m = jsonDecode(e.file.readAsStringSync()) as Map<String, dynamic>;
      m[field] = newer(m[field] as String);
      e.file.writeAsStringSync(jsonEncode(m));
      return [e.file];
    }

    test('D-4. an entry holding a page of a newer format refuses New binder and is left', () async {
      await newerRefuses((nb) => newerIn(nb, 'page'));
    });

    test('D-4. an entry holding a base of a newer format refuses New binder and is left', () async {
      await newerRefuses((nb) => newerIn(nb, 'base'));
    });

    test('D-4. a legacy pair whose page is of a newer format refuses New binder and is left', () async {
      await newerRefuses((nb) async {
        final work = inBinders(nb, 'Work');
        final stem = _legacyName(work, pageId);
        final dir = Directory(recDir('c'))..createSync(recursive: true);
        return [
          File('${dir.path}$sep$stem.canvas')..writeAsStringSync(newer(writePage(stray()))),
          File('${dir.path}$sep$stem.json')..writeAsStringSync(
            jsonEncode({'format': 1, 'folder': work, 'pageId': pageId, 'time': DateTime.now().toUtc().toIso8601String(), 'base': null}),
          ),
        ];
      });
    });

    // 2026-12-20 run-diff R-4: the next listing puts a set-aside half back, and
    // the pair is migrated then.
    for (final (what, json, canvas, page, base) in [
      ('page is newer and set aside (.cas-old)', '', '.12-ab-cd.cas-old', true, false),
      ('page is newer and set aside (.cas-verified)', '', '.12-ab-cd.cas-verified', true, false),
      ('page is newer and metadata is set aside', '.12-ab-cd.cas-old', '', true, false),
      ('base is newer and metadata is set aside', '.12-ab-cd.cas-old', '', false, true),
      ('base is newer and page is set aside', '', '.12-ab-cd.cas-old', false, true),
      ('page is newer, both halves set aside', '.12-ab-cd.cas-old', '.12-ab-cd.cas-old', true, false),
    ]) {
      test('R-4. a legacy pair whose $what refuses New binder and is left', () async {
        await newerRefuses((nb) async {
          final work = inBinders(nb, 'Work');
          final stem = _legacyName(work, pageId);
          final dir = Directory(recDir('c'))..createSync(recursive: true);
          final text = writePage(stray());
          return [
            File('${dir.path}$sep$stem.canvas$canvas')..writeAsStringSync(page ? newer(text) : text),
            File('${dir.path}$sep$stem.json$json')..writeAsStringSync(
              jsonEncode({'format': 1, 'folder': work, 'pageId': pageId, 'time': DateTime.now().toUtc().toIso8601String(), 'base': base ? newer(text) : null}),
            ),
          ];
        });
      });
    }

    test('R-4. a legacy pair under a numbered name whose page is set aside reserves its folder', () async {
      await container('c');
      final nb = build('c');
      await nb.load();
      final work = inBinders(nb, 'Work');
      final stem = '${_legacyName(work, pageId)}_dup2';
      final dir = Directory(recDir('c'))..createSync(recursive: true);
      File('${dir.path}$sep$stem.canvas.12-ab-cd.cas-old').writeAsStringSync(writePage(stray()));
      File('${dir.path}$sep$stem.json').writeAsStringSync(
        jsonEncode({'format': 1, 'folder': work, 'pageId': pageId, 'time': DateTime.now().toUtc().toIso8601String(), 'base': null}),
      );
      expect(last((await nb.createBinder(name: 'Work')).path), 'Work 2');
    });
    test('D-2. a dotted legacy pair (<stem>.backup.json and .canvas) reserves nothing, replays nothing and is left', () async {
      await dottedIsForeign((nb) async {
        final work = inBinders(nb, 'Work');
        final stem = '${_legacyName(work, pageId)}.backup';
        final dir = Directory(recDir('c'))..createSync(recursive: true);
        return [
          File('${dir.path}$sep$stem.canvas')..writeAsStringSync(writePage(stray())),
          File('${dir.path}$sep$stem.json')..writeAsStringSync(
            jsonEncode({'format': 1, 'folder': work, 'pageId': pageId, 'time': DateTime.now().toUtc().toIso8601String(), 'base': null}),
          ),
        ];
      });
    });

    test('B1. a torn unfinished write reserves nothing, for any folder, and is left', () async {
      await container('c');
      final e = await keepFirst('c', 'Work');
      final torn = File('${e.path}.1234567-1.tmp')..writeAsStringSync('{ torn');
      e.deleteSync();
      final nb = build('c');
      await nb.load();
      expect(last((await nb.createBinder(name: 'Work')).path), 'Work');
      expect(torn.readAsStringSync(), '{ torn');
    });

    test('an entry under a set-aside name reserves its name and is left under it; replay later lands nothing in the new binder', () async {
      await container('c');
      final nb = build('c');
      await nb.load();
      final absent = inBinders(nb, 'Work');
      final e = await keep(nb, absent);
      final aside = File('${e.path}.12-ab-cd.cas-old');
      await userMove(e, aside.path);
      var atMake = false;
      nb.binderHook = (point, path) async {
        if (point == 'recheck') atMake = aside.existsSync();
      };
      final s = await nb.createBinder(name: 'Work');
      expect(last(s.path), 'Work 2');
      expect(atMake, isTrue, reason: 'still under its aside name when the folder was made');
      await nb.recoverNowForTest();
      await nb.recoverNowForTest();
      expect(Directory(absent).existsSync(), isFalse);
      expect(files(Directory(s.path)), [binderFileName]);
    });

    test('a kept conflict or recovered copy for another folder does not stop New binder; one for the folder reserves it', () async {
      await container('c');
      final nb = build('c');
      await nb.load();
      final other = await keep(nb, inBinders(nb, 'Other'));
      final work = await keep(nb, inBinders(nb, 'Work'));
      await userMove(other, '${other.parent.path}$sep${stemOf(other)}-conflict-abcdef12.entry');
      await userMove(work, '${work.parent.path}$sep${stemOf(work)}-recovered-0badf00d.entry');
      expect(last((await nb.createBinder(name: 'Plain')).path), 'Plain');
      expect(last((await nb.createBinder(name: 'Work')).path), 'Work 2');
    });

    test('a stub of a recovery file refuses New binder; without it, the retry goes on', () async {
      await container('c');
      final nb = build('c');
      await nb.load();
      final e = await keep(nb, inBinders(nb, 'Other'));
      final stub = File('${e.parent.path}$sep.${last(e.path)}.icloud')..writeAsStringSync('');
      await expectLater(nb.createBinder(name: 'Plain'), refusal);
      stub.deleteSync();
      expect(last((await nb.createBinder(name: 'Plain')).path), 'Plain');
    });

    test('a file that vanishes or appears while the recovery folder is read refuses New binder; the retry goes on', () async {
      await container('c');
      final nb = build('c');
      await nb.load();
      final e = await keep(nb, inBinders(nb, 'Other'));
      final bytes = e.readAsBytesSync();
      storedReadObserver = (p) {
        if (samePath(p, e.path)) {
          storedReadObserver = null;
          e.deleteSync();
        }
      };
      await expectLater(nb.createBinder(name: 'Plain'), refusal);
      e.writeAsBytesSync(bytes);
      final late = File('${e.parent.path}${sep}late.entry');
      storedReadObserver = (p) {
        if (samePath(p, e.path)) {
          storedReadObserver = null;
          late.writeAsStringSync('{}');
        }
      };
      await expectLater(nb.createBinder(name: 'Plain'), refusal);
      expect(Directory(inBinders(nb, 'Plain')).existsSync(), isFalse);
      expect(last((await nb.createBinder(name: 'Plain')).path), 'Plain');
    });

    test('nothing under the recovery folder changes across a refused and an allowed New binder', () async {
      await container('c');
      final nb = build('c');
      await nb.load();
      final rec = recDir('c');
      final work = await keep(nb, inBinders(nb, 'Work'));
      final other = await keep(nb, inBinders(nb, 'Other'));
      await userMove(other, '${other.path}.12-ab-cd.cas-old');
      final copy = await keep(nb, oldContainer('Third'), asOldApp: true);
      await userMove(copy, '${copy.parent.path}$sep${stemOf(copy)}-conflict-abcdef12.entry');
      File('$rec${sep}torn.entry.1-1.tmp').writeAsStringSync('{ torn');
      File('$rec${sep}bad.entry').writeAsBytesSync([0x7b, 0xff]);
      final before = snapshot(rec);
      debugMarkDataless(work.path);
      try {
        await expectLater(nb.createBinder(name: 'Plain'), refusal);
      } finally {
        debugUnmarkDataless(work.path);
      }
      expect(snapshot(rec), before, reason: 'after a refusal');
      Map<String, String>? atMake;
      nb.binderHook = (point, path) async {
        if (point == 'recheck') atMake ??= snapshot(rec);
      };
      expect(last((await nb.createBinder(name: 'Work')).path), 'Work 2');
      expect(atMake, before, reason: 'when the allowed one made its folder');
    });
  });

  group('waiting points: a stale inspection never makes a folder or a binder', () {
    late _Pausing coordinator;

    Future<Notebook> ready({RecoveryLock? lock}) async {
      await container('c');
      final nb = build('c', lock: lock);
      await nb.load();
      final binders = Directory(nb.defaultBinderFolderPath)..createSync(recursive: true);
      coordinator = _Pausing(binders.path);
      registerCoordinator(binders.path, coordinator);
      return nb;
    }

    test('a recovery write between the inspection and the make: refused, nothing made, the entry kept; the retry goes on', () async {
      final nb = await ready();
      late File late;
      coordinator.beforeMake = () async => late = await keep(nb, inBinders(nb, 'Late'));
      final made = <String>[];
      nb.binderHook = (point, path) async => point == 'made' ? made.add(path) : null;
      await expectLater(nb.createBinder(name: 'Plain'), refusal);
      expect(made, isEmpty, reason: 'refused before the make');
      expect(Directory(inBinders(nb, 'Plain')).existsSync(), isFalse);
      expect(late.existsSync(), isTrue);
      expect(last((await nb.createBinder(name: 'Plain')).path), 'Plain');
    });

    for (final change in ['replaced under the same name', 'added', 'removed']) {
      test('a recovery file $change between the inspection and the make: refused; the retry goes on', () async {
        final nb = await ready();
        final e = await keep(nb, inBinders(nb, 'Other'));
        coordinator.beforeMake = () async {
          switch (change) {
            case 'added':
              File('${e.parent.path}${sep}new.entry').writeAsStringSync('{}');
            case 'removed':
              e.deleteSync();
            default:
              e.writeAsBytesSync([...e.readAsBytesSync(), 0x20]);
          }
        };
        await expectLater(nb.createBinder(name: 'Plain'), refusal);
        expect(Directory(inBinders(nb, 'Plain')).existsSync(), isFalse);
        expect(last((await nb.createBinder(name: 'Plain')).path), 'Plain');
      });
    }

    test('the recovery lock lost between the inspection and the make: refused', () async {
      final lock = _HeldElsewhere(File('${root.path}${sep}recovery.lock'))..elsewhere = false;
      addTearDown(lock.releaseForTest);
      final nb = await ready(lock: lock);
      coordinator.beforeMake = () async => lock.elsewhere = true;
      await expectLater(nb.createBinder(name: 'Plain'), refusal);
      expect(Directory(inBinders(nb, 'Plain')).existsSync(), isFalse);
    });

    test('the make refused by the coordinator: busy, nothing made, the recovery folder untouched', () async {
      final nb = await ready();
      await keep(nb, inBinders(nb, 'Other'));
      final before = snapshot(recDir('c'));
      coordinator.refuse = true;
      await expectLater(
        nb.createBinder(name: 'Plain'),
        throwsA(isA<NotebookException>().having((x) => x.message, 'message', contains('busy'))),
      );
      expect(Directory(inBinders(nb, 'Plain')).existsSync(), isFalse);
      expect(snapshot(recDir('c')), before);
    });

    test('a recovery write after the make, before the binder file is published: refused, no binder file or temporary, the folder removed, the entry kept; also after a restart', () async {
      final nb = await ready();
      late File late;
      var once = true;
      nb.binderHook = (point, path) async {
        if (point == 'made' && once) {
          once = false;
          late = await keep(nb, inBinders(nb, 'Late'));
        }
      };
      await expectLater(nb.createBinder(name: 'Plain'), refusal);
      final made = Directory(inBinders(nb, 'Plain'));
      expect(made.existsSync(), isFalse, reason: 'nothing published, the temporary deleted, the empty folder removed');
      expect(nb.binders, isEmpty);
      expect(late.existsSync(), isTrue);
      expect(last((await nb.createBinder(name: 'Plain')).path), 'Plain');
      await close(nb);
      final again = build('c');
      await again.load();
      expect([for (final b in again.binders) last(b.path)], ['Plain']);
      expect(late.existsSync(), isTrue);
    });

    test('D-1. a recovery write for the chosen folder while the publish waits for its grant: refused, nothing published, the folder removed, the entry kept; the retry takes the next number, also after a restart', () async {
      final nb = await ready();
      late File late;
      coordinator.beforeGrant = () async => late = await keep(nb, inBinders(nb, 'Plain'));
      await expectLater(nb.createBinder(name: 'Plain'), refusal);
      expect(coordinator.beforeGrant, isNull, reason: 'the publish asked for its grant');
      expect(Directory(inBinders(nb, 'Plain')).existsSync(), isFalse, reason: 'nothing published, the empty folder removed');
      expect(nb.binders, isEmpty);
      expect(late.existsSync(), isTrue);
      expect(last((await nb.createBinder(name: 'Plain')).path), 'Plain 2');
      await close(nb);
      final again = build('c');
      await again.load();
      expect([for (final b in again.binders) last(b.path)], ['Plain 2']);
      expect(Directory(inBinders(again, 'Plain')).existsSync(), isFalse, reason: 'replay put nothing there');
      expect(late.existsSync(), isTrue);
    });

    test('the publish refused and the folder\'s coordination released: the empty folder is not removed', () async {
      final nb = await ready();
      coordinator.beforeGrant = () async => keep(nb, inBinders(nb, 'Plain'));
      coordinator.afterFailure = () => unregisterCoordinator(nb.defaultBinderFolderPath);
      await expectLater(nb.createBinder(name: 'Plain'), refusal);
      expect(coordinator.afterFailure, isNull, reason: 'the publish was refused inside its grant');
      final made = Directory(inBinders(nb, 'Plain'));
      expect(made.existsSync(), isTrue, reason: 'removed with no coordination');
      expect(made.listSync(), isEmpty);
    });

    // 2026-12-20 run-diff R-1: sync puts another binder's file in the folder just made.
    Future<File> arrives(Notebook nb, String name) async {
      final dir = Directory(inBinders(nb, name))..createSync();
      return File('${dir.path}$sep$binderFileName')..writeAsStringSync(Binder.create(title: 'Theirs', color: 'blue').write());
    }

    test('R-1. another binder\'s file arrives, and a recovery write for the folder lands before this device publishes: refused, the file and the entry stay, nothing is replayed into it', () async {
      final nb = await ready();
      late File late, theirs;
      nb.binderHook = (p, path) async {
        if (p != 'made') return;
        theirs = await arrives(nb, 'Plain');
        late = await keep(nb, inBinders(nb, 'Plain'));
      };
      await expectLater(nb.createBinder(name: 'Plain'), refusal);
      nb.binderHook = null;
      expect(nb.binders, isEmpty);
      final bytes = theirs.readAsBytesSync();
      await nb.recoverNowForTest();
      expect(files(theirs.parent), [binderFileName], reason: 'the old page is not written into it');
      expect(late.existsSync(), isTrue);
      expect(last((await nb.createBinder(name: 'Plain')).path), 'Plain 2');
      expect(files(theirs.parent), [binderFileName]);
      expect(theirs.readAsBytesSync(), bytes);
      expect(late.existsSync(), isTrue);
      // Discovery, now and after a restart, doesn't list it either.
      await nb.discoverBinders();
      expect(nb.keptEditsHolds.map((h) => h.path), [isPath(theirs.parent.path)]);
      await close(nb);
      final again = build('c');
      await again.load();
      await again.discoverBinders();
      await again.recoverNowForTest();
      expect(again.binders.map((b) => last(b.path)), ['Plain 2']);
      expect(again.keptEditsHolds.map((h) => h.path), [isPath(theirs.parent.path)]);
      expect(files(theirs.parent), [binderFileName]);
      expect(late.existsSync(), isTrue);
    });

    test('R-1. a pass that runs while an earlier one adds the folder keeps the hold that add sets', () async {
      final nb = await ready();
      await nb.discoveryIdle; // the load's own pass
      final theirs = await arrives(nb, 'Plain');
      await keep(nb, inBinders(nb, 'Plain'));
      await nb.recoverNowForTest();
      // The add of the first pass holds the folder's claim, and waits for recovery.
      final claimed = Completer<void>(), go = Completer<void>();
      var roots = 0;
      nb.binderHook = (p, path) async {
        if (p == 'job' && !claimed.isCompleted) {
          unawaited(nb.recoveryStoreForTest!.transaction((tx) => go.future));
          claimed.complete();
        } else if (p == 'root-list' && claimed.isCompleted && ++roots == 2) {
          // The second pass has been through the binders folder: the add ends before it does.
          go.complete();
          await realIoUntil(() => nb.keptEditsHolds.isNotEmpty, 'the hold of the first pass');
        }
      };
      unawaited(nb.discoverBinders());
      await claimed.future;
      await nb.discoverBinders();
      expect(roots, greaterThanOrEqualTo(2), reason: 'the second pass ran');
      expect(nb.keptEditsHolds.map((h) => h.path), [isPath(theirs.parent.path)]);
      // A pass that looks at the folder and doesn't find the binder lets it go.
      nb.binderHook = null;
      theirs.deleteSync();
      await nb.discoverBinders();
      expect(nb.keptEditsHolds, isEmpty);
    });

    test('R-1. another binder\'s file arrives and the recovery files are as they were: refused, and the file is left', () async {
      final nb = await ready();
      await keep(nb, inBinders(nb, 'Other'));
      late File theirs;
      nb.binderHook = (p, path) async {
        if (p == 'made') theirs = await arrives(nb, 'Plain');
      };
      await expectLater(
        nb.createBinder(name: 'Plain'),
        throwsA(isA<NotebookException>().having((x) => x.message, 'message', contains('left in'))),
      );
      expect(nb.binders, isEmpty);
      expect(files(theirs.parent), [binderFileName]);
    });
  });

  // 0300: files are named the same way on every platform.
  for (final legacy in [false, true]) {
    test('desktop: a dotted ${legacy ? 'legacy pair (<stem>.backup.json and .canvas)' : 'entry (<stem>.backup.entry)'} replays nothing, also after a restart, and is left', () async {
      Notebook desktop() {
        final nb = Notebook(
          PageStore(Directory('${root.path}${sep}pages')),
          buildModules(),
          saveDelay: Duration.zero,
          bindersFile: File('${root.path}${sep}app${sep}binders.json'),
          recoveryDirectory: Directory('${root.path}${sep}rec'),
          settings: AppSettings(File('${root.path}${sep}app${sep}settings.json')),
          folderCheckInterval: Duration.zero,
        );
        opened.add(nb);
        settings.add(nb.settings!);
        return nb;
      }

      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      var nb = desktop();
      await nb.load();
      final work = (await nb.addBinder((Directory('${root.path}${sep}Work')..createSync()).path)).path;
      final rec = Directory('${root.path}${sep}rec')..createSync(recursive: true);
      final List<File> placed;
      if (legacy) {
        final stem = '${_legacyName(work, pageId)}.backup';
        placed = [
          File('${rec.path}$sep$stem.canvas')..writeAsStringSync(writePage(stray())),
          File('${rec.path}$sep$stem.json')..writeAsStringSync(
            jsonEncode({'format': 1, 'folder': work, 'pageId': pageId, 'time': DateTime.now().toUtc().toIso8601String(), 'base': null}),
          ),
        ];
      } else {
        final e = await keep(nb, work);
        placed = [File(e.path.replaceFirst(RegExp(r'\.entry$'), '.backup.entry'))];
        await userMove(e, placed.single.path);
      }
      final bytes = [for (final f in placed) f.readAsBytesSync()];
      await nb.recoverNowForTest();
      await close(nb);
      nb = desktop();
      await nb.load();
      await nb.recoverNowForTest();
      expect(files(Directory(work)), [binderFileName], reason: 'nothing was replayed');
      expect([for (final f in placed) f.readAsBytesSync()], bytes, reason: 'left as they are');
    });
  }

  test('on a desktop a recovery file that can\'t be read refuses New binder too', () async {
    final nb = Notebook(
      PageStore(Directory('${root.path}${sep}pages')),
      buildModules(),
      saveDelay: Duration.zero,
      bindersFile: File('${root.path}${sep}app${sep}binders.json'),
      settings: AppSettings(File('${root.path}${sep}app${sep}settings.json')),
      folderCheckInterval: Duration.zero,
    );
    opened.add(nb);
    settings.add(nb.settings!);
    await nb.load();
    final e = await keep(nb, inBinders(nb, 'Other'));
    debugMarkDataless(e.path);
    try {
      await expectLater(nb.createBinder(name: 'Plain'), refusal);
      expect(Directory(inBinders(nb, 'Plain')).existsSync(), isFalse);
    } finally {
      debugUnmarkDataless(e.path);
    }
  });
}

// The name recovery entries had before the single file (case folded).
String _legacyName(String folder, String id) {
  var h = 0xcbf29ce484222325;
  for (final u in utf8.encode('${folder.replaceAll(r'\', '/').toLowerCase()}|$id')) {
    h = ((h ^ u) * 0x100000001b3) & 0x7fffffffffffffff;
  }
  return '$id-${h.toRadixString(16)}';
}

// Runs every call; [beforeMake] (once) runs before the body of a call that
// writes in [root] itself (the make of a binder folder), and with [refuse] the
// next such call is refused. [beforeGrant] (once) runs before the body of a
// publish (a call that moves a file) under [root].
class _Pausing implements StorageCoordinator {
  _Pausing(this.root);

  final String root;
  Future<void> Function()? beforeMake;
  Future<void> Function()? beforeGrant;

  /// Runs once, when a granted call failed.
  void Function()? afterFailure;
  bool refuse = false;

  static String _n(String p) => p.replaceAll('\\', '/').replaceFirst(RegExp(r'/+$'), '').toLowerCase();

  @override
  Future<T> coordinate<T>(CoordinatedWrite write, Future<T> Function() body) async {
    if (write.intents.any((i) => i.kind == CoordinationKind.write && _n(i.path) == _n(root))) {
      if (refuse) {
        refuse = false;
        throw StorageBusy(StorageBusyReason.coordination, [root]);
      }
      final f = beforeMake;
      beforeMake = null;
      if (f != null) await f();
    }
    if (write.intents.any((i) => i.kind == CoordinationKind.move && _n(i.path).startsWith('${_n(root)}/'))) {
      final g = beforeGrant;
      beforeGrant = null;
      if (g != null) await g();
    }
    try {
      return await body();
    } on Object {
      final h = afterFailure;
      afterFailure = null;
      h?.call();
      rethrow;
    }
  }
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
